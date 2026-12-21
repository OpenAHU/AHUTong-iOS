import Foundation
import WidgetKit

struct CampusSessionSnapshot: Codable, Equatable, Sendable {
    let user: User
    let cookiesJSON: String
}

struct CampusSessionStore: Sendable {
    private let secureStore: any SecureStore
    private let account = "campus.session"

    init(secureStore: any SecureStore = KeychainSecureStore()) {
        self.secureStore = secureStore
    }

    func load() async throws -> CampusSessionSnapshot? {
        guard let data = try await secureStore.data(forAccount: account) else { return nil }
        return try JSONDecoder().decode(CampusSessionSnapshot.self, from: data)
    }

    func save(_ snapshot: CampusSessionSnapshot) async throws {
        try await secureStore.set(try JSONEncoder().encode(snapshot), forAccount: account)
    }

    func clear() async throws {
        try await secureStore.removeValue(forAccount: account)
        try await secureStore.removeValue(forAccount: StudentMailRoutes.secureAccount)
    }
}

enum CampusCookieSnapshotPolicy {
    static func isFlat(_ cookiesJSON: String) -> Bool {
        (try? JSONDecoder().decode([CampusCookie].self, from: Data(cookiesJSON.utf8))) != nil
    }

    static func isLegacyNativeDump(_ cookiesJSON: String) -> Bool {
        let lines = cookiesJSON.split(whereSeparator: \.isNewline)
        guard !lines.isEmpty else { return false }
        return lines.allSatisfy { line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                return false
            }
            return object["raw_cookie"] is String
        }
    }
}

enum AppSessionState: Equatable {
    case loading
    case signedOut
    case authenticated(User)
    case experience(User)
}

@MainActor
final class AppModel: ObservableObject {
    static let experienceUser = User(name: "安大通体验用户", studentID: "AHUTONG-EXPERIENCE")

    @Published private(set) var sessionState: AppSessionState = .loading
    @Published private(set) var reauthenticationMessage: String?

    let campusAPI: any CampusCoreAPI
    private let sessionStore: CampusSessionStore
    private let credentialStore: CredentialStore
    private let refreshCoordinator: SessionRefreshCoordinator
    private let experienceScheduleStore: ExperienceScheduleStore
    let scheduleStore: any DataStore
    private let defaults: UserDefaults
    private let accountCacheCleaner: @Sendable () async -> Void
    private var sessionGeneration = UUID()
    static let experienceEnabledKey = "session.experience-enabled"

    init(
        campusAPI: any CampusCoreAPI = RustCampusCoreAPI(),
        sessionStore: CampusSessionStore = CampusSessionStore(),
        credentialStore: CredentialStore = CredentialStore(),
        refreshCoordinator: SessionRefreshCoordinator = .shared,
        experienceScheduleStore: ExperienceScheduleStore = ExperienceScheduleStore(),
        scheduleStore: any DataStore = AppPersistence.migratingDefaults(),
        defaults: UserDefaults = .standard,
        accountCacheCleaner: @escaping @Sendable () async -> Void = {
            await AppDataCleaner.clearCaches()
        }
    ) {
        self.campusAPI = campusAPI
        self.sessionStore = sessionStore
        self.credentialStore = credentialStore
        self.refreshCoordinator = refreshCoordinator
        self.experienceScheduleStore = experienceScheduleStore
        self.scheduleStore = scheduleStore
        self.defaults = defaults
        self.accountCacheCleaner = accountCacheCleaner
    }

    #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
    convenience init(graduatePreview sample: GraduateSample) {
        let secure = InMemorySecureStore()
        let store = InMemoryDataStore()
        self.init(campusAPI: sample, sessionStore: CampusSessionStore(secureStore: secure),
                  credentialStore: CredentialStore(secureStore: secure), refreshCoordinator: SessionRefreshCoordinator(),
                  experienceScheduleStore: ExperienceScheduleStore(store: store), scheduleStore: store,
                  accountCacheCleaner: {})
        sessionState = .authenticated(GraduateSample.user)
    }
    #endif

    var isGraduatePreview: Bool {
        #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
        campusAPI is GraduateSample
        #else
        false
        #endif
    }

    var isPostgraduate: Bool {
        if case let .authenticated(user) = sessionState { return user.isPostgraduate }
        return false
    }

    var isExperienceMode: Bool {
        if case .experience = sessionState { return true }
        return false
    }

    func cachedSchedule(for user: User) async -> (courses: [Course], week: Int)? {
        let cache = UserScopedStore(store: scheduleStore, userID: user.studentID)
        let semester = Semester.current()
        let week = await ScheduleWeekRepository(api: campusAPI, cache: cache, semester: semester).cached()
        guard !week.isFallback else { return nil }
        let repository = ScheduleRepository(remote: RustScheduleRemoteDataSource(api: campusAPI), cache: cache)
        guard let courses = await repository.cachedCourses(for: semester) else { return nil }
        return (courses, week.week)
    }

    func restore(
        privacyDecision: PrivacyConsentDecision = .accepted,
        demoSession: Bool = false
    ) async {
        let generation = UUID()
        sessionGeneration = generation
        if demoSession {
            let graduate = ProcessInfo.processInfo.arguments.contains("--demo-graduate")
            sessionState = .authenticated(User(name: "测试同学", studentID: "AB220001", isPostgraduate: graduate))
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--demo-slow-session-validation") {
                try? await Task.sleep(for: .seconds(10))
            }
            #endif
            return
        }
        guard privacyDecision == .accepted else {
            if (try? await sessionStore.load()) != nil {
                await enterExperienceMode()
                return
            }
            sessionState = defaults.bool(forKey: Self.experienceEnabledKey)
                ? .experience(Self.experienceUser)
                : .signedOut
            return
        }
        if defaults.bool(forKey: Self.experienceEnabledKey) {
            sessionState = .experience(Self.experienceUser)
            return
        }
        do {
            guard let snapshot = try await sessionStore.load() else {
                guard sessionGeneration == generation else { return }
                sessionState = .signedOut
                return
            }
            guard sessionGeneration == generation else { return }
            await campusAPI.configureAcademics(postgraduate: snapshot.user.isPostgraduate, graduateClient: nil)
            guard sessionGeneration == generation else { return }
            do {
                try await campusAPI.initialize(cookiesJSON: snapshot.cookiesJSON)
                guard sessionGeneration == generation else { return }
                if CampusCookieSnapshotPolicy.isLegacyNativeDump(snapshot.cookiesJSON) {
                    let flatCookies = try await campusAPI.cookiesFlat()
                    guard sessionGeneration == generation else { return }
                    guard let decoded = try? JSONDecoder().decode(
                        [CampusCookie].self, from: Data(flatCookies.utf8)
                    ), !decoded.isEmpty else {
                        throw CampusCoreError.invalidResponse
                    }
                    try await sessionStore.save(CampusSessionSnapshot(
                        user: snapshot.user, cookiesJSON: flatCookies
                    ))
                }
                guard sessionGeneration == generation else { return }
                // The local identity and cookies are ready. Network validation may
                // take tens of seconds and must not hold the launch screen open.
                reauthenticationMessage = nil
                sessionState = .authenticated(snapshot.user)
                // With a local timetable the next real academic request can
                // validate on demand. Do not make startup compete with the QR.
                // A restored GMIS session is renewed on the first actual course or grade request.
                guard !snapshot.user.isPostgraduate, await cachedSchedule(for: snapshot.user) == nil,
                      sessionGeneration == generation else { return }
                let revision = await refreshCoordinator.revision()
                do {
                    try await campusAPI.validateSession(scope: .academic)
                } catch CampusCoreError.unauthorized {
                    guard sessionGeneration == generation else { return }
                    try await SessionRefreshCoordinator.$isPassive.withValue(true) {
                        try await refreshCoordinator.refresh(scope: .academic, observedRevision: revision) { [campusAPI] in
                            try await campusAPI.refreshSession(scope: .academic)
                        }
                    }
                }
                let refreshedSnapshot = try await sessionStore.load()
                guard sessionGeneration == generation else { return }
                reauthenticationMessage = nil
                sessionState = .authenticated(refreshedSnapshot?.user ?? snapshot.user)
            } catch CampusCoreError.credentialsUnavailable {
                guard sessionGeneration == generation else { return }
                await requireReauthentication()
            } catch CampusCoreError.credentialsRejected {
                guard sessionGeneration == generation else { return }
                await rejectCredentials(for: snapshot.user.studentID)
            } catch {
                // Transport failures and 5xx responses are not proof that the
                // Keychain session is invalid. Preserve offline access.
                guard sessionGeneration == generation else { return }
                sessionState = .authenticated(snapshot.user)
            }
        } catch {
            guard sessionGeneration == generation else { return }
            sessionState = .signedOut
        }
    }

    private func invalidateSessionRequests() async {
        await ScheduleSync.courses.invalidate(store: scheduleStore)
        await ScheduleSync.weeks.invalidate(store: scheduleStore)
        await refreshCoordinator.accountChanged()
        await campusAPI.configureAcademics(postgraduate: false, graduateClient: nil)
    }

    func completeAcademicLogin(_ result: CampusWebAuthenticationResult) async throws {
        sessionGeneration = UUID()
        guard let credentials = result.credentials else {
            throw CampusWebAuthenticationError.credentialsUnavailable
        }
        AppDiagnostics.shared.accountChanged()
        await invalidateSessionRequests()
        let canonicalID = StudentIDCanonicalizer.canonical(credentials.studentID)
        let normalizedCredentials = LoginCredentials(
            studentID: canonicalID,
            password: credentials.password
        )
        let previous = try? await sessionStore.load()
        let sameAccount = previous.flatMap {
            StudentIDCanonicalizer.canonical($0.user.studentID) == canonicalID ? $0 : nil
        }
        let existingCookies = sameAccount.flatMap {
            try? JSONDecoder().decode([CampusCookie].self, from: Data($0.cookiesJSON.utf8))
        } ?? []
        let merged = result.sessionCookies(merging: existingCookies)
        // An empty flat list would merge with the previous account in the SDK.
        let cookies = merged.isEmpty ? "" : String(decoding: try JSONEncoder().encode(merged), as: UTF8.self)
        try await campusAPI.initialize(cookiesJSON: cookies)
        let graduateClient = result.graduatePortal.map { GraduateAcademicClient(portal: $0, cookies: result.cookies) }
        // GMIS has already proved access to its protected student frame. The undergraduate
        // teaching-week endpoint cannot validate graduate accounts.
        if graduateClient == nil {
            do {
                try await campusAPI.validateSession(scope: .academic)
            } catch {
                try? await campusAPI.initialize(cookiesJSON: previous?.cookiesJSON ?? "")
                throw error
            }
        }
        let user = User(name: sameAccount?.user.name ?? canonicalID, studentID: canonicalID,
                        isPostgraduate: graduateClient != nil)
        do {
            try await credentialStore.save(normalizedCredentials)
            // Validation may rotate the school cookies; keep the resulting jar.
            let validatedCookies = try await campusAPI.dumpCookies()
            try await sessionStore.save(CampusSessionSnapshot(user: user, cookiesJSON: validatedCookies))
        } catch {
            try? await credentialStore.removeCredentials(for: canonicalID)
            try? await sessionStore.clear()
            try? await campusAPI.initialize(cookiesJSON: "")
            throw error
        }
        await campusAPI.configureAcademics(postgraduate: user.isPostgraduate, graduateClient: graduateClient)
        defaults.set(false, forKey: Self.experienceEnabledKey)
        reauthenticationMessage = nil
        sessionState = .authenticated(user)
    }

    func completeCampusCardLogin(_ result: CampusWebAuthenticationResult) async throws {
        guard let snapshot = try await sessionStore.load() else {
            throw CampusWebAuthenticationError.credentialsUnavailable
        }
        var existing = (try? JSONDecoder().decode(
            [CampusCookie].self,
            from: Data(snapshot.cookiesJSON.utf8)
        )) ?? []
        if existing.isEmpty, !CampusCookieSnapshotPolicy.isFlat(snapshot.cookiesJSON),
           let flatCookies = try? await campusAPI.cookiesFlat(),
           let migrated = try? JSONDecoder().decode([CampusCookie].self, from: Data(flatCookies.utf8)) {
            existing = migrated
        }
        let merged = CampusCookieMerger.merge(existing: existing, incoming: result.cookies)
        let cookies = String(decoding: try JSONEncoder().encode(merged), as: UTF8.self)
        try await campusAPI.initialize(cookiesJSON: cookies)
        do {
            try await campusAPI.validateSession(scope: .campusCard)
            let validatedCookies = try await campusAPI.dumpCookies()
            try await sessionStore.save(CampusSessionSnapshot(user: snapshot.user, cookiesJSON: validatedCookies))
        } catch {
            try? await campusAPI.initialize(cookiesJSON: snapshot.cookiesJSON)
            throw error
        }
    }

    func currentCredentials() async -> LoginCredentials? {
        guard let snapshot = try? await sessionStore.load() else { return nil }
        return try? await credentialStore.credentials(for: snapshot.user.studentID)
    }

    func enterExperienceMode(preserveSchedule: Bool = true) async {
        sessionGeneration = UUID()
        AppDiagnostics.shared.accountChanged()
        await invalidateSessionRequests()
        let snapshot = try? await sessionStore.load()
        if preserveSchedule, let studentID = snapshot?.user.studentID {
            await experienceScheduleStore.preserveAccountCache(userID: studentID)
        }
        let preservedSchedule = await experienceScheduleStore.snapshot()
        if let studentID = snapshot?.user.studentID {
            try? await credentialStore.removeCredentials(for: studentID)
        }
        try? await sessionStore.clear()
        try? await campusAPI.initialize(cookiesJSON: "")
        await accountCacheCleaner()
        try? await experienceScheduleStore.replace(with: preservedSchedule)
        defaults.set(true, forKey: Self.experienceEnabledKey)
        reauthenticationMessage = nil
        sessionState = .experience(Self.experienceUser)
        await publishExperienceWidget()
    }

    func prepareForRealLogin() async {
        sessionGeneration = UUID()
        AppDiagnostics.shared.accountChanged()
        await invalidateSessionRequests()
        defaults.set(false, forKey: Self.experienceEnabledKey)
        reauthenticationMessage = nil
        sessionState = .signedOut
    }

    func resetLocalData(consent: OnboardingViewModel) async -> [String] {
        sessionGeneration = UUID()
        sessionState = .loading
        reauthenticationMessage = nil
        AppDiagnostics.shared.updateConsent(.empty)
        AppDiagnostics.shared.accountChanged()
        await invalidateSessionRequests()

        var issues = [String]()
        do { try await sessionStore.clear() } catch { issues.append("校园会话") }
        do { try await credentialStore.removeAllCredentials() } catch { issues.append("钥匙串") }
        if !AppRuntime.usesIsolatedUITestStorage {
            do { try await campusAPI.initialize(cookiesJSON: "") } catch { issues.append("校园登录状态") }
        }
        issues += await AppDataCleaner.reset()
        if !(await consent.resetConsent()) { issues.append("隐私选择") }
        sessionState = .signedOut
        return issues
    }

    func signOut() async {
        sessionGeneration = UUID()
        AppDiagnostics.shared.accountChanged()
        await invalidateSessionRequests()
        if case let .authenticated(user) = sessionState {
            try? await credentialStore.removeCredentials(for: user.studentID)
        }
        try? await sessionStore.clear()
        try? await campusAPI.initialize(cookiesJSON: "")
        try? await AppRuntime.widgetSnapshotStore.save(.unavailable(.signedOut))
        if !AppRuntime.usesIsolatedUITestStorage {
            try? await SystemNotificationScheduler().removeCourseReminders()
        }
        WidgetCenter.shared.reloadTimelines(ofKind: "AHUTongScheduleWidget")
        defaults.set(false, forKey: Self.experienceEnabledKey)
        sessionState = .signedOut
    }

    func handleCredentialsRejected() async {
        let studentID: String?
        if case let .authenticated(user) = sessionState {
            studentID = user.studentID
        } else {
            studentID = (try? await sessionStore.load())?.user.studentID
        }
        if let studentID {
            await rejectCredentials(for: studentID)
        } else {
            reauthenticationMessage = "保存的登录信息已失效，请重新登录"
            sessionState = .signedOut
        }
    }

    func requireReauthentication() async {
        sessionGeneration = UUID()
        await invalidateSessionRequests()
        try? await sessionStore.clear()
        reauthenticationMessage = "登录信息需要更新，请重新登录一次"
        sessionState = .signedOut
    }

    private func rejectCredentials(for studentID: String) async {
        sessionGeneration = UUID()
        await invalidateSessionRequests()
        try? await credentialStore.removeCredentials(for: studentID)
        try? await sessionStore.clear()
        reauthenticationMessage = "保存的登录信息已失效，请重新登录"
        sessionState = .signedOut
    }

    func shareableSchedule(at now: Date, includeTeachers: Bool = true) async throws -> ScheduleSharePayload {
        let semester = Semester.current(date: now)
        let snapshot: ShortcutScheduleSnapshot?
        switch sessionState {
        case .authenticated(let user):
            snapshot = try await ScheduleShortcutStore(userID: user.studentID, dataStore: scheduleStore).load()
        case .experience:
            let experience = await experienceScheduleStore.snapshot()
            guard let week = experience.knownWeek(at: now) else { throw ScheduleShareError.notReady }
            snapshot = .make(semester: semester, courses: experience.coursesBySemester[semester.rawValue] ?? [],
                             currentWeek: week, referenceDate: now, updatedAt: experience.updatedAt)
        default:
            throw ScheduleShareError.notReady
        }
        guard let snapshot,
              snapshot.semester == Semester.sharing(at: now, cached: snapshot.semester, start: snapshot.semesterStart),
              (0..<20).contains(ScheduleCalendar.weekOffset(from: snapshot.semesterStart, to: now)) else {
            throw ScheduleShareError.notReady
        }
        return try ScheduleSharePayload(semester: snapshot.semester.rawValue, start: snapshot.semesterStart, courses: snapshot.courses, includeTeachers: includeTeachers)
    }

    private func publishExperienceWidget() async {
        let snapshot = await experienceScheduleStore.snapshot()
        let current = Semester.current()
        let courses = snapshot.coursesBySemester[current.rawValue] ?? []
        let now = Date()
        let widget = snapshot.knownWeek(at: now).map {
            ScheduleWidgetSnapshot.make(courses: courses, currentWeek: $0, updatedAt: now)
        } ?? .unavailable(.expired)
        try? await AppRuntime.widgetSnapshotStore.save(widget)
        WidgetCenter.shared.reloadTimelines(ofKind: "AHUTongScheduleWidget")
    }
}

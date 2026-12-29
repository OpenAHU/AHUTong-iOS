import Foundation
import WidgetKit

@MainActor
enum AppDataCleaner {
    /// Revoking consent uses this narrower path and restores the user's experience timetable.
    static func clearCaches() async {
        _ = await clearCaches(fullReset: false)
    }

    static func reset() async -> [String] {
        await clearCaches(fullReset: true)
    }

    private static func clearCaches(fullReset: Bool) async -> [String] {
        let isolated = AppRuntime.usesIsolatedUITestStorage
        var issues: [String] = []
        let defaults = AppRuntime.sessionDefaults
        if fullReset {
            // This API only owns Application Support/Background/photo.jpg, never a Photos asset.
            do { try AppBackgroundStore.shared.clear() } catch { issues.append("背景副本") }
        }
        clearPreferences(defaults, fullReset: fullReset)
        if !isolated {
            do { try await SystemNotificationScheduler().removeCourseReminders() }
            catch { issues.append("课程提醒") }
            do { _ = try await CourseLiveActivityCoordinator.shared.setEnabled(false, courses: [], currentWeek: 1) }
            catch { issues.append("实时活动") }
            do { try await AppPersistence.clearCaches() }
            catch { issues.append("课表及缓存") }
            await LaundryTokenStore.shared.clear()

            let files = FileManager.default
            let support = URL.applicationSupportDirectory.appendingPathComponent("AHUTong", isDirectory: true)
            if files.fileExists(atPath: AnnualReportResources.root.path) {
                do { try files.removeItem(at: AnnualReportResources.root) } catch { issues.append("年度报告") }
            }
            issues += removeFiles(support: support, temporary: files.temporaryDirectory, fullReset: fullReset)
            if fullReset {
                URLCache.shared.removeAllCachedResponses()
                HTTPCookieStorage.shared.removeCookies(since: .distantPast)
                if files.fileExists(atPath: SentryConfiguration.cacheURL.path) { issues.append("诊断缓存") }
                do { try ScheduleHolidayStore.shared.removeDownloads() } catch { issues.append("节假日缓存") }
            }
        }
        do { try await AppRuntime.widgetSnapshotStore.save(.unavailable(.signedOut)) }
        catch ScheduleWidgetStoreError.sharingUnavailable {
            // Without a configured group there is no accessible automatic snapshot.
        } catch { issues.append("小组件") }
        if !isolated { WidgetCenter.shared.reloadTimelines(ofKind: "AHUTongScheduleWidget") }
        return issues
    }

    static func clearPreferences(_ defaults: UserDefaults, fullReset: Bool) {
        let keys = ["home.widget-layout", "schedule.show-all", "schedule.preview-next", "home.default-payment-code",
                    "notifications.course-reminders", "notifications.live-activity"]
        let prefixes = ["annual.", "home.", "schedule.", "theme.", "appearance.", "weather.", "background.", "account.",
                        "users.", "experience.", "session.", "notifications.", "diagnostics.", "updates.",
                        "repository.", "debug.mock.", "evaluation.", "locker.", "laundry."]
        // Keep legacy pending-order keys as well as the durable payment journal until reconciliation.
        for key in defaults.dictionaryRepresentation().keys {
            if keys.contains(key) || key.hasPrefix("campus-card.balance.") || key.hasPrefix(DebugRuntimeSettings.endpointKeyPrefix)
                || (fullReset && prefixes.contains(where: key.hasPrefix)) {
                defaults.removeObject(forKey: key)
            }
        }
    }

    static func removeFiles(support: URL, temporary: URL, fullReset: Bool) -> [String] {
        var targets = [
            ("旧缓存", support.appendingPathComponent("Cache")),
            ("学习资料", support.appendingPathComponent("Repository")),
            ("旧课表快照", support.appendingPathComponent("schedule-widget.json")),
            ("邮件附件", temporary.appendingPathComponent("AHUTong-Mail")),
            ("临时日志", temporary.appendingPathComponent("feedback-exports"))
        ]
        if fullReset {
            targets.append(("校历", support.appendingPathComponent("SchoolCalendar")))
            targets.append(("洗衣房台账", support.appendingPathComponent("Laundry")))
        }
        return targets.compactMap { label, url in
            do { try FileManager.default.removeItem(at: url); return nil }
            catch CocoaError.fileNoSuchFile { return nil }
            catch { return label }
        }
    }
}

import Foundation

/// Annual report H5 contract v2. Monetary amounts are whole fen and dates are campus local days.
struct AnnualReportPayload: Codable, Equatable, Sendable {
    enum SceneId: String, Codable, CaseIterable, Sendable {
        case cover, bill, meals, breakfast, breakfastEarly, dinner, extremes, wallet, window
        case exam, hardestDay, attendance, punch, timetable, earlyWeekend, classDays
        case activity, fullestDay, personaCode, finale
    }

    // A missing source is an explicit null. Synthesized Optional encoding would omit its key.
    @propertyWrapper
    struct Nullable<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
        var wrappedValue: Value?

        init(wrappedValue: Value?) { self.wrappedValue = wrappedValue }

        init(from decoder: Decoder) throws {
            wrappedValue = try decoder.singleValueContainer().decode(Value?.self)
        }

        func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            try value.encode(wrappedValue)
        }
    }

    let schemaVersion: Int
    let year: Int
    let timezone: String
    let scenes: [SceneId]
    let coverage: Coverage
    let missingSources: [MissingSource]

    var hasData: Bool {
        coverage.card.available || coverage.timetable.available || coverage.attendance.available || coverage.exam.available
    }

    @Nullable var persona: Persona?
    @Nullable var bill: Bill?
    @Nullable var meals: Meals?
    @Nullable var breakfast: Breakfast?
    @Nullable var breakfastEarly: Breakfast?
    @Nullable var extremes: Extremes?
    @Nullable var window: Window?
    @Nullable var exam: Exam?
    @Nullable var attendance: Attendance?
    @Nullable var punch: Punch?
    @Nullable var timetable: Timetable?
    @Nullable var activity: Activity?
    @Nullable var fullestDay: FullestDay?
    @Nullable var wallet: Wallet?
    @Nullable var dinner: Dinner?
    @Nullable var classDays: ClassDays?
    @Nullable var personaCode: PersonaCode?

    struct Persona: Codable, Equatable, Sendable {
        @Nullable var major: String?
        @Nullable var department: String?
        @Nullable var gradeLabel: String?
        @Nullable var campus: String?
        @Nullable var birthDate: String?
        @Nullable var admissionDate: String?
        @Nullable var daysSinceAdmission: Int?
        @Nullable var highSchool: String?
        @Nullable var lifeShareAtAHU: Double?
        @Nullable var daysSinceBirth: Int?
    }

    struct Bill: Codable, Equatable, Sendable {
        let totalExpenseFen: Int64
        let expenseCount: Int
        let activeDays: Int
        let monthly: [MonthExpense]
        @Nullable var maxDay: MaxDay?
        let maxDayMeals: [MealLine]
        let canteenFen: Int64
        let canteenCount: Int
        let nonCanteenFen: Int64
        let nonCanteenCount: Int
    }

    struct MonthExpense: Codable, Equatable, Sendable {
        let month: String
        let expenseFen: Int64
        let count: Int
        let canteenFen: Int64
        let canteenCount: Int
    }

    struct MaxDay: Codable, Equatable, Sendable {
        let date: String
        let expenseFen: Int64
        let count: Int
    }

    struct MealLine: Codable, Equatable, Sendable {
        let time: String
        let amountFen: Int64
        let name: String
    }

    struct MealValues<T: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
        let breakfast: T
        let lunch: T
        let dinner: T
        let night: T
    }

    struct Meals: Codable, Equatable, Sendable {
        let amountsFen: MealValues<Int64>
        let counts: MealValues<Int>
        let amountShare: MealValues<Double>
        let countShare: MealValues<Double>
    }

    struct Breakfast: Codable, Equatable, Sendable {
        let eligibleDays: Int
        let consumptionDays: Int
        let classDays: Int
        let breakfastDays: Int
        let rate: Double
        let earlyEightDays: Int
        let earlyEightBreakfastDays: Int
        let earlyEightRate: Double
        let otherDays: Int
        let otherBreakfastDays: Int
        let otherRate: Double
    }

    struct MealMoment: Codable, Equatable, Sendable {
        let date: String
        let time: String
        let amountFen: Int64
    }

    struct Extremes: Codable, Equatable, Sendable {
        @Nullable var earliestMeal: MealMoment?
        @Nullable var latestNight: MealMoment?
    }

    struct WindowTop: Codable, Equatable, Sendable {
        let terminal: String
        @Nullable var windowName: String?
        let canteen: String
        let location: String
        let mealCount: Int
        let avgFen: Int64
    }

    struct Window: Codable, Equatable, Sendable {
        let mappingAvailable: Bool
        @Nullable var top: WindowTop?
    }

    struct LuckySeat: Codable, Equatable, Sendable {
        let seatNum: String
        let count: Int
    }

    struct HardestDay: Codable, Equatable, Sendable {
        let date: String
        let startTime: String
        let endTime: String
        let spanMinutes: Int
        let examCount: Int
        let courses: [String]
    }

    struct BusiestDay: Codable, Equatable, Sendable {
        let date: String
        let count: Int
    }

    struct Exam: Codable, Equatable, Sendable {
        let count: Int
        let roomCount: Int
        @Nullable var luckySeat: LuckySeat?
        @Nullable var hardestDay: HardestDay?
        @Nullable var busiestDay: BusiestDay?
        let backToBackCount: Int
        let weekCount: Int
        @Nullable var mainRoom: String?
    }

    struct CourseCount: Codable, Equatable, Sendable {
        let name: String
        let count: Int
    }

    struct Attendance: Codable, Equatable, Sendable {
        let normal: Int
        let late: Int
        let absent: Int
        let leave: Int
        let rate: Double
        let courseCount: Int
        @Nullable var topCourse: CourseCount?
    }

    struct PunchEarliest: Codable, Equatable, Sendable {
        let date: String
        let courseName: String
        let punchTime: String
        let startTime: String
        let leadMinutes: Int
    }

    struct PunchTightest: Codable, Equatable, Sendable {
        let date: String
        let courseName: String
        let punchTime: String
        let startTime: String
        let leadSeconds: Int
    }

    struct PunchBuilding: Codable, Equatable, Sendable {
        let name: String
        let count: Int
        let source: String
    }

    struct Punch: Codable, Equatable, Sendable {
        @Nullable var earliest: PunchEarliest?
        @Nullable var tightest: PunchTightest?
        @Nullable var topBuilding: PunchBuilding?
        @Nullable var leadMedianSeconds: Int?
        @Nullable var leadMeanSeconds: Int?
        let lastMinuteCount: Int
    }

    struct BuildingCount: Codable, Equatable, Sendable {
        let name: String
        let count: Int
    }

    struct Timetable: Codable, Equatable, Sendable {
        let semesterCount: Int
        let courseCount: Int
        let sessionCount: Int
        let totalMinutes: Int
        let earlyEightCount: Int
        let weekendSessionCount: Int
        @Nullable var topBuilding: BuildingCount?
    }

    struct SourceRange: Codable, Equatable, Sendable {
        let available: Bool
        @Nullable var from: String?
        @Nullable var to: String?
        let recordCount: Int
    }

    struct ExamCoverage: Codable, Equatable, Sendable {
        let available: Bool
        let semesterCount: Int
        @Nullable var from: String?
        @Nullable var to: String?
    }

    struct TimetableCoverage: Codable, Equatable, Sendable {
        let available: Bool
        let semesters: [String]
        @Nullable var from: String?
        @Nullable var to: String?
    }

    struct Coverage: Codable, Equatable, Sendable {
        @Nullable var dataStartAt: String?
        let card: SourceRange
        let attendance: SourceRange
        let exam: ExamCoverage
        let timetable: TimetableCoverage
    }

    struct MissingSource: Codable, Equatable, Sendable {
        let id: String
        let label: String
        let action: String
    }

    struct Activity: Codable, Equatable, Sendable {
        let activeDays: Int
        let longestStreak: Int
        @Nullable var streakStart: String?
        @Nullable var streakEnd: String?
        let days: [ActivityDay]
    }

    struct ActivityDay: Codable, Equatable, Sendable {
        let date: String
        let meals: Int
        let classes: Int
        let punches: Int
    }

    struct FullestDay: Codable, Equatable, Sendable {
        let date: String
        let events: Int
        let startTime: String
        let endTime: String
        let spanMinutes: Int
        let places: [String]
    }

    struct Wallet: Codable, Equatable, Sendable {
        @Nullable var balanceMinFen: Int64?
        @Nullable var balanceMaxFen: Int64?
        @Nullable var firstMeal: MealMoment?
        @Nullable var lastMeal: MealMoment?
        @Nullable var priciestMeal: MealMoment?
    }

    struct Dinner: Codable, Equatable, Sendable {
        let eveningClassDays: Int
        let beforeClass: Int
        let afterClass: Int
        let skipped: Int
    }

    struct ClassDays: Codable, Equatable, Sendable {
        let earlyEightDays: Int
        let weekendClassDays: Int
        @Nullable var fullest: ClassDayFullness?
    }

    struct ClassDayFullness: Codable, Equatable, Sendable {
        let date: String
        let units: Int
        let courses: [String]
    }

    struct PersonaCode: Codable, Equatable, Sendable {
        let earlyBird: Bool
        let loyal: Bool
        let lastMinute: Bool
    }
}

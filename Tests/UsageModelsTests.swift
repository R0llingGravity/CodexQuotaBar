import Foundation

@main
enum UsageModelsTests {
    static func main() {
        let resetAt: Int64 = 1_786_324_067
        let fixture: [String: Any] = [
            "id": 2,
            "result": [
                "rateLimits": [
                    "primary": [
                        "usedPercent": 10,
                        "windowDurationMins": 10_080,
                        "resetsAt": resetAt
                    ],
                    "secondary": NSNull(),
                    "planType": "plus"
                ]
            ]
        ]

        guard let snapshot = UsageSnapshot.parse(response: fixture, now: Date(timeIntervalSince1970: 100)) else {
            fatalError("解析真实接口结构失败")
        }
        precondition(snapshot.windows.count == 1)
        precondition(snapshot.windows[0].remainingPercent == 90)
        precondition(snapshot.windows[0].label == "每周")
        precondition(snapshot.fiveHourWindow == nil)
        precondition(snapshot.weeklyWindow == snapshot.windows[0])
        precondition(snapshot.planType == "plus")
        precondition(snapshot.windows[0].resetsAt == Date(timeIntervalSince1970: TimeInterval(resetAt)))

        let dualWindowFixture: [String: Any] = [
            "result": [
                "rateLimits": [
                    "primary": ["usedPercent": 60, "windowDurationMins": 300],
                    "secondary": ["usedPercent": 20, "windowDurationMins": 10_080]
                ]
            ]
        ]
        let dual = UsageSnapshot.parse(response: dualWindowFixture)!
        precondition(dual.windows.map(\.label) == ["5 小时", "每周"])
        precondition(dual.fiveHourWindow?.remainingPercent == 40)
        precondition(dual.weeklyWindow?.remainingPercent == 80)
        precondition(dual.mostConstrainedWindow?.remainingPercent == 40)
        precondition(UsageFormatting.progressBar(remainingPercent: 64) == "●●●●●●○○○○")

        precondition(TaskActivitySnapshot(activeCount: 1, completedCount: 1).completedFraction == "½")
        precondition(TaskActivitySnapshot(activeCount: 1, completedCount: 2).completedFraction == "⅔")
        precondition(TaskActivitySnapshot(activeCount: 1, completedCount: 3).completedFraction == "¾")
        precondition(TaskActivitySnapshot.idle.completedFraction == nil)

        let countdownNow = Date(timeIntervalSince1970: 1_000_000)
        precondition(
            UsageFormatting.compactResetCountdown(
                to: countdownNow.addingTimeInterval(3 * 3_600 + 10 * 60),
                now: countdownNow
            ) == "3h"
        )
        precondition(
            UsageFormatting.compactResetCountdown(
                to: countdownNow.addingTimeInterval(12 * 60 + 20),
                now: countdownNow
            ) == "12m"
        )
        precondition(
            UsageFormatting.compactResetCountdown(
                to: countdownNow.addingTimeInterval(30),
                now: countdownNow
            ) == "1m"
        )
        precondition(
            UsageFormatting.compactResetCountdown(
                to: countdownNow.addingTimeInterval(3 * 3_600 + 40 * 60),
                now: countdownNow
            ) == "4h"
        )
        precondition(
            UsageFormatting.compactResetCountdown(
                to: countdownNow.addingTimeInterval(7 * 86_400 + 2 * 3_600),
                now: countdownNow
            ) == "7d"
        )
        precondition(UsageFormatting.compactResetCountdown(to: nil, now: countdownNow) == "--")

        print("UsageModelsTests: passed")
    }
}

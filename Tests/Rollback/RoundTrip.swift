import Foundation

// Compiled separately with each generation of the real core by check.sh.
@main enum RoundTrip {
    static func main() async throws {
        for version in [1, 2] {
            let file = try StateFile(directory: URL(fileURLWithPath: "synthetic-\(version)"))
            let date = Date(timeIntervalSince1970: 1_776_000_000)
            func sample(_ total: Int64) -> Sample {
                Sample(date: date.addingTimeInterval(Double(total)),
                       nodes: [Node(id: "n", name: "Synthetic", groups: ["g": "Group"])],
                       counters: ["k": Counter(nodeID: "n", total: total)])
            }
            let step = CommandLine.arguments[1]
            var state = try file.load()
            if step == "create" {
                var plan = Plan()
                plan.timeZone = "UTC"
                plan.name = "Synthetic"
                plan.quota = 1000
                plan.groupIDs = ["g"]
                plan.appearance = PlanAppearance(bar: "112233", darkBar: "445566")
                if version == 2 { plan.fixedReset = FixedReset(days: 30, year: 2026, month: 1, day: 1) }
                state.options.theme = .tide
                state.options.cliWrite = true
                state.options.reminders.enabled = true
                state.options.reminders.fast = false
                try state.ledger.save(plan, used: 890, sample: sample(0), now: date)
                let notices = try state.ledger.ingest(sample(10), reminders: state.options.reminders)
                precondition(notices.map(\.kind) == [.low])
                try file.save(state)
                continue
            }
            let plan = state.ledger.plans[0]
            let id = plan.id
            precondition(state.version == version && state.options.cliWrite && state.options.theme == .tide)
            precondition(plan.appearance == PlanAppearance(bar: "112233", darkBar: "445566"))
            precondition(state.ledger.accounts[id]?.cycle == Cycle(plan: plan, at: date))
            precondition(state.ledger.accounts[id]?.used == (step == "verify" ? 890 : 900))
            #if CURRENT
            precondition(state.ledger.accounts[id]?.grant == nil)
            if step == "enable" {
                let journal = try Journal(file: file)
                let stamp = EditStamp(plan: plan, version: 0, now: sample(11).date)
                let grant = AutoGrant(resource: opaqueID("synthetic"), groups: plan.groupIDs)
                _ = try await journal.edit(.authorize(id, grant, date), now: sample(11).date, stamp: stamp)
                let saved = try file.load()
                precondition(saved.ledger.accounts[id]?.grant == grant)
            } else {
                // The old writer dropped consent even though the separate cursor still exists.
                precondition(FileManager.default.fileExists(atPath: "synthetic-\(version)/auto-calibration.json"))
                let notices = try state.ledger.ingest(sample(31), reminders: state.options.reminders)
                precondition(notices.isEmpty && state.ledger.accounts[id]?.used == 901)
                precondition(state.ledger.accounts[id]?.uncertain == false)
                print("ledger v\(version) upgrade, rollback and re-upgrade passed")
            }
            #else
            _ = try state.ledger.ingest(sample(20))
            precondition(state.ledger.accounts[id]?.used == 910)
            try state.ledger.save(plan, used: 890, sample: sample(20), now: sample(20).date)
            try file.save(state)
            #endif
        }
    }
}

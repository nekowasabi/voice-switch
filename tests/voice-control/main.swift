import Foundation

typealias TE = TriageExecution
let rules = TE.Rules(routes: [.selfTask: 1, .lookUp: 2], heavy: [.lookUp: [0]])
var state = TE.State(rows: ["u1": TE.Row(), "u2": TE.Row()])

func observe(_ action: String? = nil, _ params: [Any] = []) throws {
    var observation: [String: Any] = ["state": [
        "alive": state.alive, "crashes": state.crashes,
        "stage": state.rows.mapValues(\.stage.rawValue),
        "persisted": state.rows.mapValues(\.persisted.rawValue),
        "verdict": state.rows.mapValues { $0.kind?.rawValue ?? "none" },
        "verified": state.rows.mapValues(\.verified),
        "route": state.rows.mapValues { $0.routeIndex ?? -1 },
        "runRoute": state.rows.mapValues { $0.runRouteIndex ?? -1 },
        "runKind": state.rows.mapValues { $0.runKind?.rawValue ?? "none" },
        "graced": state.rows.mapValues(\.graced), "userOK": state.rows.mapValues(\.userOK),
        "runs": state.rows.mapValues(\.runs), "dismissed": state.rows.mapValues(\.dismissed),
    ] as [String: Any]]
    observation["action"] = action
    if !params.isEmpty { observation["params"] = params }
    print(String(decoding: try JSONSerialization.data(withJSONObject: observation), as: UTF8.self))
}

let steps: [(String, [Any], TE.Event)] = [
    ("Classify", ["u1", "look_up", true, false], .classify("u1", .kind(.lookUp), verified: true, flagged: false)),
    ("SwitchDestination", ["u1", 1, false, false], .switchDestination("u1", 1, verified: false, flagged: false)),
    ("Classify", ["u2", "self_task", false, false], .classify("u2", .kind(.selfTask), verified: false, flagged: false)),
    ("GraceExpire", ["u2"], .graceExpire("u2")),
    ("Start", ["u2"], .start("u2")),
    ("Crash", [], .crash),
    ("Restart", [], .restart),
    ("Dismiss", ["u2"], .dismiss("u2")),
    ("SendNow", ["u1"], .sendNow("u1", .lookUp, routeIndex: 1)),
    ("Start", ["u1"], .start("u1")),
    ("Run", ["u1"], .run("u1")),
    ("Record", ["u1"], .record("u1")),
]
try observe()
for (action, params, event) in steps {
    guard let next = TE.reduce(state, event, rules: rules) else { fatalError("Refused \(action) \(params)") }
    state = next.state
    try observe(action, params)
}

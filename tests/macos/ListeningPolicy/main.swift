func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

var policy = ListeningPolicy()
expect(policy.shouldListen, "Listening is on by default")
policy.microphoneConnected = true
expect(!policy.shouldListen, "Connecting the selected microphone pauses listening")
policy.microphoneConnected = false
expect(policy.shouldListen, "Disconnecting the selected microphone resumes listening")

policy.toggle()
policy.microphoneConnected = true
policy.microphoneConnected = false
expect(!policy.shouldListen, "Disconnecting keeps a manual pause")
policy.microphoneConnected = true
policy.toggle()
expect(!policy.shouldListen, "Manually enabling listening while connected waits for disconnection")
policy.microphoneConnected = false
expect(policy.shouldListen, "Disconnection applies the manual choice made while connected")

policy.microphoneConnected = true
policy.toggle()
policy.microphoneConnected = false
expect(!policy.shouldListen, "Pausing while connected cancels automatic resume")
policy.toggle()

policy.configureMeet(inCall: true)
expect(!policy.shouldListen, "A call pauses listening")
policy.microphoneConnected = true
policy.configureMeet(inCall: false)
expect(!policy.shouldListen, "Ending a call does not override the connected microphone")
policy.configureMeet(inCall: true)
policy.microphoneConnected = false
expect(!policy.shouldListen, "Disconnecting does not override a call")
policy.toggle()
expect(policy.shouldListen, "Manually resuming overrides the current call")
policy.configureMeet(inCall: true)
expect(policy.shouldListen, "The current call stays overridden at the next observation")
policy.microphoneConnected = true
expect(!policy.shouldListen, "A call override cannot override the connected microphone")
policy.configureMeet(inCall: false)
policy.microphoneConnected = false
policy.configureMeet(inCall: true)
expect(!policy.shouldListen, "The next call pauses again")
policy.configureMeet(inCall: false)
expect(policy.shouldListen, "Ending the call resumes with the microphone disconnected")

var relaunched = ListeningPolicy(paused: true)
expect(!relaunched.shouldListen && relaunched.userPaused, "A relaunched app keeps the user's pause")
relaunched.microphoneConnected = true
relaunched.microphoneConnected = false
expect(!relaunched.shouldListen, "Disconnecting after a relaunch keeps the pause")
relaunched.toggle()
expect(relaunched.shouldListen && !relaunched.userPaused, "The user can resume after a relaunch")

let hung = ["PATH": "/bin", "VOICE_SWITCH_TEST_START_HANG": "60"]
let handed = relaunchEnvironment(hung, countKey: "COUNT", count: 2, paused: true)
expect(handed == ["PATH": "/bin", "COUNT": "2", ListeningPolicy.pausedKey: "1"], "A relaunch hands over the pause and the count")
expect(relaunchEnvironment(handed, countKey: "COUNT", count: 0, paused: false) == ["PATH": "/bin", "COUNT": "0"],
       "A pause the user ended is not handed to the next relaunch")

print("ListeningPolicy: ok")

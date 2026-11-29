---- MODULE ConfigLaunch ----
\* Property: 設定ファイルを自分で壊していない利用者が、起動できない状態にならない (cannot-start implies userBroke).
\* file classes: "both" = old and new build accept it; "old" = only the old build accepts it; "none" = both reject it.
\* Gate = TRUE: the new build passed this skill's differential check, so no file is in class "old".
EXTENDS Naturals
CONSTANT Gate
VARIABLES build, proc, file, userBroke, app, loaded
vars == <<build, proc, file, userBroke, app, loaded>>

\* ConfigFile.init / ConfigFile.load: a build either decodes the file or throws.
Accepts(b, f) == f = "both" \/ (f = "old" /\ b = "old")

Init == /\ build = "old" /\ proc = "old" /\ userBroke = FALSE /\ app = "off" /\ loaded = "both"
        /\ file \in (IF Gate THEN {"both"} ELSE {"both", "old"})

\* The user saves a file that both builds reject (a typo, bad JSON, a value out of range).
EditBreak == /\ file' = "none" /\ userBroke' = TRUE /\ UNCHANGED <<build, proc, app, loaded>>
\* The user repairs it; closing the alert and relaunching is what comes next.
EditFix == /\ file = "none" /\ file' = "both" /\ userBroke' = FALSE
           /\ app' = (IF app = "alert" THEN "off" ELSE app) /\ UNCHANGED <<build, proc, loaded>>

\* ConfigFile.reloadIfChanged (Config.swift): success replaces cfg, failure logs "config reload failed" and keeps cfg.
\* The running process is the one that was launched, so it uses proc, not the installed build.
Reload == /\ app = "listening" /\ loaded' = (IF Accepts(proc, file) THEN file ELSE loaded)
          /\ UNCHANGED <<build, proc, file, userBroke, app>>

\* The user quits (menu 終了) or dismisses the alert.
Quit == /\ app # "off" /\ app' = "off" /\ UNCHANGED <<build, proc, file, userBroke, loaded>>

\* AppDelegate.applicationDidFinishLaunching (MacApp.swift:2788-2790): ConfigFile(path:) accepted -> listening,
\* thrown -> fail("設定ファイルを読めません") and the listener never starts.
Launch == /\ app = "off" /\ proc' = build /\ UNCHANGED <<build, file, userBroke>>
          /\ IF Accepts(build, file) THEN app' = "listening" /\ loaded' = file
             ELSE app' = "alert" /\ UNCHANGED loaded

\* Installing the new build (make install / app update). A running process keeps its old code until it quits.
Install == build = "old" /\ build' = "new" /\ UNCHANGED <<proc, file, userBroke, app, loaded>>

\* Terminal no-op, so TLC reports no deadlock once everything has happened.
Idle == UNCHANGED vars

Next == EditBreak \/ EditFix \/ Reload \/ Quit \/ Launch \/ Install \/ Idle
Spec == Init /\ [][Next]_vars

\* Alert shown means the user broke the file themselves (no lockout from a build change).
NoLockout == app = "alert" => userBroke
\* A running app only holds settings its own build accepted (a failed reload never installs bad settings).
Kept == app = "listening" => Accepts(proc, loaded)
====

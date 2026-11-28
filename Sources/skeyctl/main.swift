import Foundation

// skeyctl: sends `SkeyCommand`s to the running skey app. Behavior in docs/ARCHITECTURE.md ("Commands: URL scheme
// and skeyctl"). The logic lives in `SkeyCtl` so it can be tested; this file only runs it.
exit(SkeyCtl.run(arguments: Array(CommandLine.arguments.dropFirst())).rawValue)

import Foundation

// skey-probe — developer CLI. Read-only: never posts events, never installs event taps, never performs AX actions.
//
//   skey-probe scan [--bundle <id> | --pid <pid>] [--limit N] [--no-menubar] [--search-text]
//                   [--display N | --filter x,y,w,h]    AX scan, prints stats + targets (+ search fields)
//   skey-probe scroll-areas [--bundle <id> | --pid <pid>]   prints scroll areas
//   skey-probe search <query> [--bundle <id>]            ranked search matches, other layouts included
//   skey-probe windows                                   window switcher list with label anchors and timing
//   skey-probe mc [--delay N]                            waits N s, dumps the Mission Control overview
//   skey-probe focused                                   focused element, text input or not, window frame
//   skey-probe layouts                                   ASCII-capable layout, translated defaults, layouts
//   skey-probe render-hints <out.png> [--bundle <id>]    renders hint labels (from a live scan, or synthetic)
//   skey-probe render-grid <out.png> [--typed q|qy|qya] [--nudge dx,dy]   renders the grid overlay for the main
//                                                         screen (a third key: that subgrid key held)
//   skey-probe render-scroll <out.png>                   renders a synthetic scroll overlay
//   skey-probe render-hud <out.png> <text>
//   skey-probe render-windows <out.png> [--live | --mc] [--typed s] [--no-titles]   window switcher overlay
//   skey-probe render-search <out.png> [--query q] [--pending s] [--bundle <id> [--no-chromium]]   search bar + labels
//   skey-probe render-free <out.png>                     the free-mode cursor indicator styles
//
// Subcommands live in AXCommands.swift (scan, scroll-areas, search, windows, mc, focused, layouts) and
// RenderCommands.swift (render-*).

let usage = """
    usage: skey-probe <command> ...
      scan [--bundle id | --pid pid] [--limit N] [--no-menubar] [--search-text] [--display N | --filter x,y,w,h]
           [--timeout S] [--max N] [--no-chromium] [--gecko] [--no-titles] [--repeat K] [--check-cancel]
           [--ignore-occlusion]
      scroll-areas [--bundle id | --pid pid] [--timeout S] [--repeat K]
      search <query> [--bundle id | --pid pid] [--limit N] [--display N | --filter x,y,w,h] [--no-chromium]
           [--timeout S]
      windows [--repeat K]
      mc [--delay N] [--repeat K]
      focused [--delay N]
      layouts
      prewarm [--bundle id | --pid pid]
      render-hints <out.png> [options]
      render-grid <out.png> [options]   (--user-config: your layout; --backdrop 0..1, --label-scale,
                                         --cursor-action primary|rightButton|move|drag|other)
      (render-hints/-grid/-search/-free: --preset skeyDark|skeyLight|pastel|highContrast,
       --appearance <file.json>, or --user-config for your look)
      render-scroll <out.png> [options]
      render-hud <out.png> <text>
      render-windows <out.png> [--live | --mc] [--typed s] [--no-titles]
      render-search <out.png> [--query q] [--pending s] [--bundle id [--no-chromium]]
      render-free <out.png>
    """

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first, command != "help", command != "--help", command != "-h" else {
    print(usage)
    exit(args.isEmpty ? 2 : 0)
}
let rest = Array(args.dropFirst())

if runAXCommand(command, rest) || runRenderCommand(command, rest) {
    exit(0)
}
print("unknown command: \(command)")
print(usage)
exit(2)

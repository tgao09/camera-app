import Foundation

// Compiled together with the sources of CamCore by scripts/make-neutral-lut.sh.
try Data(CubeLook.neutral709().text().utf8).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

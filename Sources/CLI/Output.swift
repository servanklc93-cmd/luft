import Foundation

/// Prints a line straight to standard output, unbuffered: whoever reads us through a
/// pipe is waiting for it. Not print with setvbuf, because Swift 6 on Linux won't let us
/// name C's `stdout`; and not fflush(nil), which also throws away unread input.
func out(_ items: Any...) {
    FileHandle.standardOutput.write(Data((items.map { "\($0)" }.joined(separator: " ") + "\n").utf8))
}

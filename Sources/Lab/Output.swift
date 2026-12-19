import Foundation

/// Prints a line and sends it on at once: whoever reads our output through a pipe is
/// waiting for it. (Not setvbuf: Swift 6 on Linux won't let us name C's `stdout`.)
func out(_ items: Any...) {
    print(items.map { "\($0)" }.joined(separator: " "))
    fflush(nil)
}

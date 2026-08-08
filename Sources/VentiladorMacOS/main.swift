// The GUI and privileged helper are separate executables. The main app can
// never enter a root mode or interpret privileged command-line arguments.

import Foundation
import Darwin

guard geteuid() != 0 else {
    FileHandle.standardError.write(Data("VentiladorMacOS refuses to run its GUI as root.\n".utf8))
    exit(77)
}

VentiladorMacOSApp.main()

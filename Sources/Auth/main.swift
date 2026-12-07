import Foundation
import AuthCore

// Writing to a closed agent pipe must never crash Auth.
signal(SIGPIPE, SIG_IGN)

let arguments = CommandLine.arguments

if let i = arguments.firstIndex(of: "--make-icon") {
    guard i + 1 < arguments.count else {
        FileHandle.standardError.write("usage: Auth --make-icon <iconset-dir>\n".data(using: .utf8)!)
        exit(2)
    }
    do {
        try AppIcon.writeIconset(to: arguments[i + 1])
        print("Wrote iconset -> \(arguments[i + 1])")
        exit(0)
    } catch {
        FileHandle.standardError.write("make-icon failed: \(error)\n".data(using: .utf8)!)
        exit(1)
    }
}

if let i = arguments.firstIndex(of: "--self-test") {
    let phase = i + 1 < arguments.count ? arguments[i + 1] : "all"
    SelfTestRunner.runAndExit(phase: phase)
}

MainActor.assumeIsolated { AuthApplication.run() }

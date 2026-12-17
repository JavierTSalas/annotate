import AnnotateCore
import ArgumentParser
import Foundation
#if canImport(AVFoundation)
import AVFoundation
import AppKit
#endif

// `annotate settings`, `annotate onboarding` and `annotate permissions`.
// The app watches the settings file, so a change here takes effect at once.

var settingsSubcommands: [ParsableCommand.Type] {
    var list: [ParsableCommand.Type] = [SettingsCommand.self, OnboardingCommand.self]
    #if canImport(AVFoundation)
    list.append(PermissionsCommand.self)
    #endif
    return list
}

/// The settings file: `--file`, then `ANNOTATE_SETTINGS_FILE`, then the default.
struct SettingsFileOption: ParsableArguments {
    @Option(name: .customLong("file"), help: ArgumentHelp(
        "The settings file. Default: $ANNOTATE_SETTINGS_FILE, else ~/Library/Application Support/Annotate/settings.json",
        valueName: "path"))
    var path: String?

    var url: URL {
        if let path { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
        return Self.defaultURL
    }

    static var defaultURL: URL {
        if let env = ProcessInfo.processInfo.environment["ANNOTATE_SETTINGS_FILE"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath)
        }
        return AnnotateSettings.defaultURL
    }

    func load() throws -> AnnotateSettings { try AnnotateSettings.load(from: url) }
    func save(_ s: AnnotateSettings) throws { try s.save(to: url) }
}

extension AnnotateSettings.Key: ExpressibleByArgument {
    public init?(argument: String) {
        let normalized = argument.replacingOccurrences(of: "-", with: "_").lowercased()
        self.init(rawValue: normalized)
    }

    public static var allValueStrings: [String] { allCases.map(\.rawValue) }
}

struct SettingsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "settings",
        abstract: "Show and change the settings of Annotate.",
        discussion: "The running app reads each change at once. No restart is needed.",
        subcommands: [Show.self, Get.self, Set.self, Reset.self, Path.self]
    )

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print every setting. A * marks a changed value.")
        @OptionGroup var file: SettingsFileOption
        @Flag(help: "Print JSON, as the file stores it.") var json = false
        @Flag(name: .customLong("explain"), help: "Add one line of help for each key.") var explain = false

        func run() throws {
            let s = try file.load()
            if json { return try printJSON(s) }
            let d = AnnotateSettings()
            let width = AnnotateSettings.Key.allCases.map(\.rawValue.count).max() ?? 0
            for key in AnnotateSettings.Key.allCases {
                let value = s.value(for: key)
                let mark = value == d.value(for: key) ? " " : "*"
                let name = key.rawValue.padding(toLength: width, withPad: " ", startingAt: 0)
                print("\(mark) \(name)  \(value)")
                if explain { print("  \(String(repeating: " ", count: width))  \(key.help)") }
            }
        }
    }

    struct Get: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print one setting.")
        @OptionGroup var file: SettingsFileOption
        @Argument(help: "The key, for example expiry_seconds.") var key: AnnotateSettings.Key

        func run() throws { print(try file.load().value(for: key)) }
    }

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change one setting. Exit code 1 on an invalid value.",
            discussion: """
            Examples:
              annotate settings set expiry_seconds 30
              annotate settings set hotkey ctrl+opt+d
              annotate settings set ink_color '#FF5B45'
              annotate settings set sync_mode drive_folder
            """)
        @OptionGroup var file: SettingsFileOption
        @Argument(help: "The key, for example expiry_seconds.") var key: AnnotateSettings.Key
        @Argument(help: "The new value.") var value: String

        func run() throws {
            var s = try file.load()
            do { try s.set(key, to: value) } catch let e as AnnotateSettings.InvalidValue {
                FileHandle.standardError.write(Data("Error: \(e.description)\n".utf8))
                throw ExitCode(1)
            }
            try file.save(s)
            print("\(key.rawValue) = \(s.value(for: key))")
        }
    }

    struct Reset: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Put one setting, or all of them, back to the default.")
        @OptionGroup var file: SettingsFileOption
        @Argument(help: "The key. Omit it with --all.") var key: AnnotateSettings.Key?
        @Flag(help: "Reset every setting. Onboarding shows again.") var all = false

        func validate() throws {
            if (key == nil) == !all { throw ValidationError("Give one key, or --all.") }
        }

        func run() throws {
            var s = try file.load()
            if let key { s.reset(key) } else { s = AnnotateSettings() }
            try file.save(s)
            print(key.map { "\($0.rawValue) = \(s.value(for: $0))" } ?? "All settings reset.")
        }
    }

    struct Path: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the path of the settings file.")
        @OptionGroup var file: SettingsFileOption
        func run() { print(file.url.path) }
    }
}

struct OnboardingCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "onboarding",
        abstract: "Inspect or restart onboarding.",
        subcommands: [Status.self, Reset.self, Steps.self]
    )

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print whether onboarding is complete, and the step to resume.")
        @OptionGroup var file: SettingsFileOption
        @Flag(help: "Print JSON.") var json = false

        struct Output: Encodable { var completed: Bool, resumeStep: String?, resumeNumber: Int? }

        func run() throws {
            let s = try file.load()
            // The step that the app saved. This command does not use its own permissions:
            // in a terminal they are the permissions of the terminal, not of Annotate.
            let step: OnboardingStep? = s.onboardingCompleted ? nil : (s.onboardingStep ?? .draw)
            if json {
                return try printJSON(Output(completed: s.onboardingCompleted, resumeStep: step?.rawValue,
                                            resumeNumber: step?.number))
            }
            if let step {
                print("Not complete. Saved step: \(step.number) of \(OnboardingStep.count), \(step.title)")
                print("At the next start the app passes over a step whose permission is granted.")
            } else {
                print("Complete.")
            }
        }
    }

    struct Reset: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show onboarding again at the next start, or now if the app runs.")
        @OptionGroup var file: SettingsFileOption
        @Option(help: "Start at this step instead of the first.") var step: String?

        func run() throws {
            var s = try file.load()
            do { try s.set(.onboardingStep, to: step ?? "none") } catch let e as AnnotateSettings.InvalidValue {
                throw ValidationError(e.reason)
            }
            s.onboardingCompleted = false
            try file.save(s)
            print("Onboarding resets. It starts at step \((s.onboardingStep ?? .draw).number) of \(OnboardingStep.count).")
        }
    }

    struct Steps: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the onboarding steps.")
        func run() {
            for step in OnboardingStep.allCases {
                print("\(step.number). \(step.rawValue.padding(toLength: 16, withPad: " ", startingAt: 0)) \(step.title)\(step.isOptional ? "  (can skip)" : "")")
            }
        }
    }
}

/// Permission states as text. On Linux there is nothing to ask.
enum Probe {
    static var screenRecording: String {
        #if canImport(AVFoundation)
        return CGPreflightScreenCaptureAccess() ? "granted" : "not granted"
        #else
        return "not applicable"
        #endif
    }

    static var microphone: String {
        #if canImport(AVFoundation)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return "granted"
        case .notDetermined: return "not asked"
        case .denied: return "denied"
        case .restricted: return "restricted"
        @unknown default: return "unknown"
        }
        #else
        return "not applicable"
        #endif
    }
}

#if canImport(AVFoundation)
struct PermissionsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "permissions",
        abstract: "Check permissions and open their pane in System Settings.",
        discussion: """
        macOS grants permissions to an app. When you run this command in a \
        terminal, it reports the permissions of the terminal app. The Settings \
        window of Annotate shows the permissions of Annotate.
        """,
        subcommands: [Status.self, Open.self, Reset.self]
    )

    enum Kind: String, ExpressibleByArgument, CaseIterable {
        case screen, microphone
        case systemAudio = "system-audio"

        var anchor: String {
            switch self {
            case .screen: return "Privacy_ScreenCapture"
            case .microphone: return "Privacy_Microphone"
            case .systemAudio: return "Privacy_AudioCapture"
            }
        }

        var url: URL {
            URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        }

        var tccService: String {
            switch self {
            case .screen: return "ScreenCapture"
            case .microphone: return "Microphone"
            case .systemAudio: return "AudioCapture"
            }
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the permission states. Exit code 1 if one is missing.")
        @Flag(help: "Print JSON.") var json = false
        struct Output: Encodable { var screenRecording: String, microphone: String, systemAudio: String }

        func run() throws {
            // macOS has no API that reads System Audio Recording. The app checks it with a sound.
            let out = Output(screenRecording: Probe.screenRecording, microphone: Probe.microphone, systemAudio: "unknown")
            if json { try printJSON(out) } else {
                print("Screen Recording  \(out.screenRecording)")
                print("Microphone        \(out.microphone)")
                print("System Audio      unknown (macOS does not tell; check it in Settings > Permissions)")
            }
            if out.screenRecording != "granted" || out.microphone != "granted" { throw ExitCode(1) }
        }
    }

    struct Open: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Open the pane in System Settings.")
        @Argument(help: "screen, microphone or system-audio.") var kind: Kind
        func run() { NSWorkspace.shared.open(kind.url) }
    }

    struct Reset: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Remove the grants of Annotate, to test onboarding from zero.",
            discussion: "Runs `tccutil reset` for the bundle id. Quit Annotate first.")
        @Option(help: "The bundle id.") var bundleId = "app.annotate.Annotate"
        @Argument(help: "screen, microphone or system-audio. Omit for all.") var kind: Kind?

        func run() throws {
            for k in kind.map({ [$0] }) ?? Kind.allCases {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                p.arguments = ["reset", k.tccService, bundleId]
                try p.run()
                p.waitUntilExit()
                print("\(k.rawValue): \(p.terminationStatus == 0 ? "reset" : "tccutil failed (\(p.terminationStatus))")")
            }
        }
    }
}
#endif

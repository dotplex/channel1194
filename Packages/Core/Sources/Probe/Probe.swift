// probe: connects to a VPN server with a profile through Bridge, without a network
// interface and without admin rights, and reports what it sees.

import Bridge
import Darwin
import Foundation
import Shared

@main
struct Probe {
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let options: Options
        do {
            options = try Options.parse(Array(CommandLine.arguments.dropFirst()))
        } catch {
            if !error.message.isEmpty { printError(error.message) }
            FileHandle.standardError.write(Data((Options.usage + "\n").utf8))
            exit(2)
        }
        exit(run(options))
    }

    static func run(_ options: Options) -> Int32 {
        let profile: String
        do {
            profile = try String(contentsOfFile: options.profilePath, encoding: .utf8)
        } catch {
            printError("cannot read the profile: \(error.localizedDescription)")
            return 1
        }

        // The text the session hands the core, by the same rule.
        let coreText = ProfileDirectives.coreText(for: profile)
        let evaluation = ProfileEvaluation.evaluate(profile: coreText)
        if evaluation.isError {
            printError("profile error: \(evaluation.message)")
            return 1
        }
        print(Report.evaluation(evaluation))
        if let line = Report.certificate(evaluation) { print(line) }
        if let line = Report.unusableDirectives(evaluation.unusableDirectives) { print(line) }

        let configuration = TunnelConfiguration(profile: coreText)
        do throws(Credentials.ReadError) {
            try applyCredentials(options: options, evaluation: evaluation, to: configuration)
        } catch {
            printError(error.message)
            return 1
        }
        configuration.guiVersion = "core-probe 1.0"
        switch options.ipVersion {
        case 4: configuration.transportIPVersion = .iPv4
        case 6: configuration.transportIPVersion = .iPv6
        default: break
        }
        switch options.compression {
        case .no: configuration.compressionMode = .no
        case .yes: configuration.compressionMode = .yes
        case .asym: configuration.compressionMode = .asymmetric
        case nil: break
        }
        configuration.allowNonPreferredDataCiphers = options.legacyCiphers

        let queue = DispatchQueue(label: "probe.delegate")
        let session = ProbeSession(options: options, queue: queue)
        let client = TunnelClient(configuration: configuration, delegate: session, delegateQueue: queue)
        queue.sync { session.client = client }
        session.startTimeout()
        client.connect()

        if let failure = session.waitForEnd() {
            printError(failure)
            return 1
        }
        return 0
    }

    /// Reads the credentials the profile needs into `configuration`. Messages name what is
    /// missing, never a value.
    static func applyCredentials(options: Options, evaluation: ProfileEvaluation,
                                 to configuration: TunnelConfiguration) throws(Credentials.ReadError) {
        if !evaluation.isAutologin {
            guard let path = options.authFilePath else {
                throw Credentials.ReadError(message: "the profile needs a user name and password; give them with --auth-file")
            }
            let credentials = try Credentials.readAuth(path: path)
            if !evaluation.staticChallenge.isEmpty && credentials.staticChallengeResponse == nil {
                throw Credentials.ReadError(message: "the profile has a static challenge; put the answer on line 3 of the auth file")
            }
            configuration.username = credentials.username
            configuration.password = credentials.password
            configuration.staticChallengeResponse = credentials.staticChallengeResponse
        }
        if evaluation.privateKeyPasswordRequired {
            guard let path = options.keyPasswordFilePath else {
                throw Credentials.ReadError(message: "the profile's private key needs a password; give it with --key-password-file")
            }
            configuration.privateKeyPassword = try Credentials.readKeyPassword(path: path)
        }
    }

    static func printError(_ message: String) {
        FileHandle.standardError.write(Data("probe: \(message)\n".utf8))
    }
}

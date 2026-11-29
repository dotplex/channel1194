// Command-line options of the probe.

struct Options: Equatable {
    var profilePath = ""
    var ping = false
    var pingTarget: IPAddress?
    var verbose = false
    var timeout = 30
    var ipVersion = 0
    var authFilePath: String?
    var keyPasswordFilePath: String?
    var compression: Compression?
    var legacyCiphers = false

    /// Compression modes the probe can ask for; without one the core's default applies.
    enum Compression: String, Equatable {
        case no, yes, asym
    }

    static let usage = """
    usage: probe <profile.ovpn> [options]
      --ping                  send an echo request through the tunnel and wait for the reply
      --ping-target <address> address to ping instead of the tunnel gateway
      --ip-version 4|6        address family of the connection to the server
      --auth-file <path>      file with the user name (line 1), password (line 2) and,
                              for a static challenge, the answer (line 3)
      --key-password-file <path>
                              file whose first line is the private key's password
      --compression no|yes|asym
                              compression mode (default: the core's)
      --legacy-ciphers        also offer CBC data ciphers, not only AEAD ones
      --timeout <seconds>     give up after this many seconds (default 30)
      --verbose               print the core's log lines
    """

    struct ParseError: Error, Equatable {
        let message: String
    }

    static func parse(_ arguments: [String]) throws(ParseError) -> Options {
        var options = Options()
        var index = 0
        func value(for name: String) throws(ParseError) -> String {
            index += 1
            guard index < arguments.count else { throw ParseError(message: "\(name) needs a value") }
            return arguments[index]
        }
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--ping":
                options.ping = true
            case "--ping-target":
                let text = try value(for: argument)
                guard let address = IPAddress(text) else { throw ParseError(message: "not an IP address: \(text)") }
                options.pingTarget = address
                options.ping = true
            case "--verbose":
                options.verbose = true
            case "--timeout":
                let text = try value(for: argument)
                guard let seconds = Int(text), seconds > 0 else { throw ParseError(message: "not a positive number: \(text)") }
                options.timeout = seconds
            case "--ip-version":
                let text = try value(for: argument)
                guard text == "4" || text == "6" else { throw ParseError(message: "--ip-version takes 4 or 6") }
                options.ipVersion = Int(text)!
            case "--auth-file":
                options.authFilePath = try value(for: argument)
            case "--key-password-file":
                options.keyPasswordFilePath = try value(for: argument)
            case "--legacy-ciphers":
                options.legacyCiphers = true
            case "--compression":
                let text = try value(for: argument)
                guard let mode = Compression(rawValue: text) else { throw ParseError(message: "--compression takes no, yes or asym") }
                options.compression = mode
            case "-h", "--help":
                throw ParseError(message: "")
            default:
                if argument.hasPrefix("-") { throw ParseError(message: "unknown option: \(argument)") }
                guard options.profilePath.isEmpty else { throw ParseError(message: "more than one profile given") }
                options.profilePath = argument
            }
            index += 1
        }
        guard !options.profilePath.isEmpty else { throw ParseError(message: "no profile given") }
        return options
    }
}

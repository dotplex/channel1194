# Channel 1194

A free, open-source VPN client for Apple TV. It imports a standard `.ovpn` profile and connects to an OpenVPN® server: your own, your employer's or your provider's. The app has no service of its own, no account and no analytics.

Channel 1194 is not affiliated with OpenVPN Inc. OpenVPN® is a registered trademark of OpenVPN Inc.

## Features

- **Import from a phone or computer.** The Apple TV shows an address, a QR code and a six-digit code. A phone or computer in the same network opens the page and sends the `.ovpn` file.
- **Download from a web address.** Without a second device, type the address of the `.ovpn` file on the Apple TV. HTTPS only.
- **Several profiles,** stored on the Apple TV only, in its Keychain.
- **Sign-in** with a client certificate, a user name and password, a code from an authenticator app (`static-challenge`) or a password-protected private key, alone or together.
- **Servers.** UDP and TCP, IPv4 and IPv6, TLS 1.2 and 1.3, `tls-auth`, `tls-crypt` and `tls-crypt-v2`, AES-GCM and ChaCha20-Poly1305, AES-CBC when the profile names it, LZ4 compression.
- **Connect On Demand,** and start and stop from tvOS Settings.
- **Status** with duration, addresses and traffic counters, and a log of the current or last connection.

Requires tvOS 17.0 or later. Developed and tested on tvOS 27.

## Limits

- A profile must be one file with its certificates and keys inline (`<ca>`, `<cert>`, `<key>`). A profile that refers to separate files is refused at import, with the reason.
- Of the challenges, only a static one is supported. A server that asks its question after the password (a dynamic challenge) is not.
- No LZO compression.
- The import page is plain HTTP in the local network. The profile is encrypted in the browser before it is sent (HPKE, RFC 9180, with the six-digit code in the key derivation). This protects it from someone who reads the traffic, not from someone who can change it.

## Building

You need a Mac with Xcode 27.2 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.46.0. Generate the project and build for the simulator, in this folder:

```bash
xcodegen generate
xcodebuild -project App.xcodeproj -scheme App -destination 'platform=tvOS Simulator,name=Apple TV 4K (4th generation)' build
```

The simulator cannot run a VPN tunnel; a stand-in replaces it there. The same `xcodebuild` command with `test` runs the app's tests, and `swift test` in `Packages/Core` runs the package's tests on the Mac.

To run on an Apple TV you need a paid Apple Developer Program membership, because the app uses the Network Extensions capability. Copy `Config/Signing.sample.xcconfig` to `Local/Signing.local.xcconfig`, enter your team identifier, and set a bundle identifier of your own in `APP_BUNDLE_IDENTIFIER` at the top of `project.yml`.

## How it is built

The app is SwiftUI. A packet-tunnel extension runs the OpenVPN 3 core library with OpenSSL. Everything except the screens is in the Swift package `Packages/Core`; its target `Bridge`, a thin Objective-C++ layer on the core's client API (`client/ovpncli.hpp`), is the only place where Swift meets C++.

The package also holds a command-line program for the Mac that connects to a server with the same code, without a network interface and without admin rights:

```bash
swift run Probe <profile.ovpn> --ping
```

All dependencies are in the repository as source, under `Packages/Core/Vendor`, at pinned versions. Nothing is downloaded at build time, and there are no prebuilt binaries. `python3 -I scripts/vendor.py --check` checks that the vendored files are what upstream published.

## Licences

Our own code is under the MIT licence, see [LICENSE](LICENSE). The vendored sources keep their own licences, which are in their folders and on the app's Licenses screen. The app contains no GPL or AGPL code.

| Component | Version | Licence |
|---|---|---|
| OpenVPN 3 core | 3.11.8 | MPL 2.0 (offered as AGPL 3.0 or MPL 2.0; used under MPL 2.0) |
| OpenSSL | 3.5.9 | Apache 2.0 |
| asio | 1.24.0, with the patches OpenVPN 3 carries | BSL 1.0 |
| LZ4 | 1.11.1, library only | BSD 2-Clause |
| noble-curves, noble-hashes, noble-ciphers | 2.4.0, script in the import page | MIT |

## Privacy and support

The app collects no data. The full policy is in [PRIVACY.md](PRIVACY.md) and in the app under Settings, Privacy Policy.

Contact details are on the support page: <https://www.dotplex.com/ie/channel1194>

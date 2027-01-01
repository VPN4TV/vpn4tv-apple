# VPN4TV for iPhone, iPad, Apple TV and Mac

VPN client for iOS, iPadOS, tvOS and macOS. A fork of [sing-box-for-apple](https://github.com/SagerNet/sing-box-for-apple) with the core and the protocol bridges of VPN4TV. It works with VPN4TV keys and with the keys of other providers.

- For the Mac: [vpn4tv.com/desktop](https://vpn4tv.com/desktop), macOS 13 or later, Apple silicon and Intel
- Privacy policy: [vpn4tv.com/privacy](https://vpn4tv.com/privacy)
- Support: [t.me/vpn4tv_support](https://t.me/vpn4tv_support), info@vpn4tv.com
- Also for [Android and Android TV](https://github.com/VPN4TV/vpn4tv-native) and for [Windows, macOS and Linux](https://github.com/VPN4TV/vpn4tv-desktop)

## Building

1. `Libbox.xcframework`, the core. Clone [sing-box-xhttp](https://github.com/VPN4TV/sing-box-xhttp) next to this folder and run there:
   ```bash
   go run ./cmd/internal/build_libbox -target apple -platform ios,tvos,macos
   ```
   It puts the framework into this folder.
2. `VPN4TVTrustTunnel.xcframework`, the TrustTunnel bridge, from [trusttunnel-client](https://github.com/VPN4TV/trusttunnel-client).
3. Open `sing-box.xcodeproj` and set your own team and `BASE_PACKAGE_IDENTIFIER`. The schemes: `SFI` for iPhone and iPad, `SFT` for Apple TV, `SFM` for the Mac App Store, `SFM.System` for the program from our site (a system extension, signed with a Developer ID).

The tag `v<version>` is the source of a version for iPhone, iPad and Apple TV, `v<version>-mac` of one for the Mac.

## License

```
Copyright (C) 2022 by nekohasekai <contact-sagernet@sekai.icu>

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program. If not, see <http://www.gnu.org/licenses/>.
```
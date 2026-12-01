# Oriel Browser — privacy notes (public preview draft)

Oriel keeps browser state (including history, bookmarks, settings and profiles)
on the local device; normal Chromium profiles also hold site cookies and storage.
These records are not all encrypted by Oriel. The separate password/TOTP vault
uses authenticated encryption and a password-based key derivation function. The
optional remembered master password uses macOS Keychain. Private tabs use
an off-the-record WebEngine profile and exclude the password capture/fill agent;
explicit downloads and files saved by the user remain on disk. Private browsing
is not anonymity and does not hide traffic from network operators or sites.

Navigation and search send the relevant requests to the destination site or chosen
search provider. Address-bar suggestions in the reviewed implementation are local.
Websites may collect data independently, request permissions and use tracking.
Translation inference is local; required model files can be downloaded from the
configured HTTPS model host when the user agrees. This exposes ordinary network
metadata such as the IP address to that host; page text is processed locally by
the translation service. Local-only storage is not protection against malware or
an attacker with access to an unlocked account or device.

The reviewed code does not establish a public cloud sync/analytics service. This
is not a promise that Qt/Chromium or websites make no background network requests.
Verify actual release network behavior and add controller/contact, retention,
user rights and other applicable legal information if the public project collects
or processes personal information (e.g. issue reporting or a website). Do not
publish browser profiles, data directories, logs or screenshots containing private
information. This draft must be reviewed before public distribution.

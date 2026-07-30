# swiftstories

`swiftstories` is a Swift command-line utility that downloads publicly available Instagram stories and highlights for one or more usernames. It was written on MacOS but should run on any platform where Swift is available.

It uses anonymous public story-viewer backends and saves media to local folders.

## Features

- Download stories with one command
- Download highlights (`--highlights`)
- Handle multiple users in a single run (`-u user1 -u user2`)
- Save output to a custom directory (`--output`)
- Configurable backend API (`--api`)

## Requirements

- macOS 13 or newer
- Swift 5.9+
- Internet connection

## Download

Clone the repository

```bash
git clone https://github.com/dominictristram/swiftstories.git
```

## Build

```bash
swift build
```

## Usage

```bash
swift run swiftstories -u <username> --stories
```

### Common examples

Download stories for one user:

```bash
swift run swiftstories -u nasa --stories
```

Download stories and highlights:

```bash
swift run swiftstories -u nasa --stories --highlights
```

Download for multiple users:

```bash
swift run swiftstories -u nasa -u natgeo --stories
```

Set custom output directory:

```bash
swift run swiftstories -u nasa --stories --output ./downloads
```

Use a different backend endpoint:

```bash
swift run swiftstories -u nasa --stories --api https://insta-stories-viewer.com
```

Debug HTML extraction:

```bash
swift run swiftstories -u nasa --stories --debug
```

## CLI options

```text
USAGE: swiftstories [--users <users> ...] [--stories] [--highlights] [--output <output>] [--api <api>] [--debug]

OPTIONS:
  -u, --users <users>     Instagram username(s)
  -s, --stories           Download stories
  -H, --highlights        Download highlights
  -o, --output <output>   Directory for data storage
  --api <api>             Backend API base URL (default: https://insta-stories-viewer.com)
  --debug                 Save page HTML to /tmp/swiftstories_debug.html for debugging
  -h, --help              Show help information
```

## Output structure

Default structure:

```text
users/
  <username>/
    stories/
      <yyyy>/
        <MM>/
          <dd>/
            story_001.jpg|mp4
            story_002.jpg|mp4
    highlights/
      <highlight_name>_<id>/
        ...
```

## Regular Download

If you want to automatically download the stories of a user every day you can do this with
launchd.

Create a text file at `~/Library/LaunchAgents/com.some.identifier.swiftstories.plist` as
follows, replacing `installpath` with the full path of where you installed swiftstories and
`instagramusername` with the Instagram user you wish to regularly download stories from:

```text
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
 "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>

    <key>Label</key>
    <string>com.some.identifier.swiftstories</string>

    <key>WorkingDirectory</key>
    <string>/installpath/swiftstories</string>

    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/env</string>
        <string>swift</string>
        <string>run</string>
        <string>swiftstories</string>
        <string>-u</string>
        <string>instagramusername</string>
        <string>--stories</string>
    </array>

    <!-- Runs once per day at 08:00 -->
    <key>StartCalendarInterval</key>
    <dict>
        <key>Hour</key>
        <integer>8</integer>
        <key>Minute</key>
        <integer>0</integer>
    </dict>

    <key>StandardOutPath</key>
    <string>/tmp/swiftstories.log</string>

    <key>StandardErrorPath</key>
    <string>/tmp/swiftstories.error.log</string>

    <key>RunAtLoad</key>
    <false/>

</dict>
</plist>
```

Validate the file, then register the LaunchAgent for the current user:

```bash
plutil -lint ~/Library/LaunchAgents/com.some.identifier.swiftstories.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.some.identifier.swiftstories.plist
```

If `bootstrap` reports `Bootstrap failed: 5: Input/output error`, the LaunchAgent may already be registered. Check its status with:

```bash
launchctl print gui/$(id -u)/com.some.identifier.swiftstories
```

If that command prints the service details, it is loaded. You can run it immediately to test it (without waiting for the scheduled time):

```bash
launchctl kickstart -k gui/$(id -u)/com.some.identifier.swiftstories
```

To apply changes after editing the plist, unregister it and register it again:

```bash
launchctl bootout gui/$(id -u) ~/Library/LaunchAgents/com.some.identifier.swiftstories.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.some.identifier.swiftstories.plist
```

The example writes normal output and errors to the following files:

```bash
tail -f /tmp/swiftstories.log
tail -f /tmp/swiftstories.error.log
```

Errors are written to standard error and cause `swiftstories` to exit with a non-zero status.
When output is redirected (as it is under launchd), log messages include timestamps and omit
terminal colour codes. Conditions such as a private account or no current stories are warnings,
not command failures.

## Notes

- This tool only works for publicly accessible content from accounts/backends that return media links.
- Backend availability and page structure can change over time.
- Respect Instagram's Terms of Service and local laws when using this project.

## License

Released under the GNU General Public License v3.0 (GPL-3.0).

License text: https://www.gnu.org/licenses/gpl-3.0.en.html

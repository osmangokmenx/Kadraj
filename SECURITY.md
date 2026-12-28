# Security

Please report a vulnerability privately through the repository's **Security → Report a vulnerability** page, not in a
public issue. Include the version, your macOS version and the steps to reproduce it. You can expect a first answer
within a week. Fixes go into the newest release.

## What matters most here

- Hidden content that can be recovered from an exported picture.
- Keystrokes read while a password field is active, or stored without both keystroke display and "Keep recordings editable"
  being on for that recording.
- A `kadraj://` link that captures, writes or deletes without the person seeing it.
- Any network connection other than the update check and the download it offers, both to GitHub.
- An update that is installed without coming from this repository, with a wrong checksum or by another signer.

## Known by design

A `.kadraj` project keeps the original picture so it stays editable, including what is below a redaction. Share an
exported picture, not the project. The app says so when a project with redactions is saved.

A recording kept editable has the plain screen, the sound and any keys that were shown in separate files inside the
history folder. They are deleted together with the history entry. A video exported from the editor contains none of them.

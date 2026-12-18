# Security

## Report a concern privately

Email the address on [AI Archeology’s GitHub profile](https://github.com/aiarcheology-com)
with “HeadlessKit security” in the subject. Include the affected version or commit, platform,
impact and a minimal example using synthetic data. Keep sensitive details out of public
issues and pull requests. Omit endpoint files, credentials, personal data and raw app logs.

## Running HeadlessKit

- Keep app adapters under `#if DEBUG`. The `HeadlessHost` trait is for host tools only.
  [Check your Release build](docs/RELEASE.md#check-it) before shipping.
- Use a test account and a backend where changes are safe. Commands and
  [agent tools](docs/AUTOMATION.md#agent-tools) can modify real data. Review the build
  command in `headless.json` and the scenario steps before running an unfamiliar checkout.
- Keep the listener on loopback. Treat `Headless/endpoint.json` as private because it
  contains the connection token. Review state, event output, recordings, reports and
  transferred files before sharing them.

# Assent

An iOS app for approving an AI agent's requests: notifications with Approve and Deny actions, Face ID unlock, and a built-in Tailscale node ([TailscaleKit](https://github.com/tailscale/libtailscale)) for reaching the broker on your tailnet. It pairs with [the-broker](https://github.com/natevick/the-broker).

**This is a reference for you to fork.**

## Building your fork

1. Put your Team ID in `Config/Local.xcconfig` (git-ignored): `DEVELOPMENT_TEAM = YOURTEAMID`
2. Change the `codes.vick.*` bundle IDs and the App Group `group.codes.vick.broker` to your own.
3. Build TailscaleKit: `tools/tailscale/build.sh` (needs Go, through mise).
4. Open `Broker.xcodeproj` and run the App scheme.

## License

[PolyForm Shield 1.0.0](LICENSE.md): use, change and share it for anything except a product that competes with it.

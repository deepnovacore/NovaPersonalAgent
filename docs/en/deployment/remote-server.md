# Sync server (hub)

> Release builds use the encrypted server we run by default, with no address to enter when you add a device. Read this page only if you want a server of your own.

Multi-device Spaces exchange encrypted logs through a sync server. It stores only ciphertext, the member chain and device public keys; it runs no model and cannot read the content. Every device keeps the whole Space, keeps working while the server is down, and catches up once it is back.

See the [hub guide](../../../relay/README.md) for deployment, TLS and Docker; phones need `openSpaceCreation` enabled in the deployment config to create Spaces. See [Multiple devices](../multi-device.md) for joining, removing and recovering, and the [self-hosted hub guide](self-hosted-hub.md) for a step-by-step setup over Tailscale.

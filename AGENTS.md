# Santiago

Shared application behavior belongs in the [Rust client](docs/shared-logic.md).
Keep platform code focused on display, storage and operating-system services.
Keep all transit queries local, including retries. Only metadata and train formations use network RPCs.

Run the relevant tests and report anything unverified. The [repository map](docs/repository.md)
links to build instructions and shared fixtures.

# Changelog

Notable changes per release. Versions follow the `version` in `mix.exs`; each
release is tagged `v<version>`.

## 0.3.1

- `make docker_image` builds with the default docker builder again, so the
  image for `make docker_deploy` is loaded locally (0.3.0 built it in the
  multi-arch builder and never loaded it).

## 0.3.0

- Demo mode: `docker run -e DEMO_MODE=true …` starts the app with fresh
  sample data and the demo login on the log-in page. Bank connections,
  payments, uploads, MCP, notifications and outside downloads are switched
  off.
- The demo data moved from `scripts/demo_data.exs` into `Finance.Demo`; the
  script keeps its options.
- The Docker image is multi-arch (linux/amd64 and linux/arm64), so it also
  runs on Apple Silicon Macs and Raspberry Pi.

## 0.2.1

- The app shows its correct version (0.2.0 still displayed 0.1.0).
- README with screenshots.

## 0.2.0

- First public release of the source code.

## 0.1.0

- First tagged release: Docker image and macOS DMG.

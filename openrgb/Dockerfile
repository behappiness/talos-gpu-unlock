# syntax=docker/dockerfile:1.10
# OpenRGB as a Talos extension service. Talos has no libraries for a Qt program, so the service runs in its own
# Debian userland: Debian's slim image plus OpenRGB's official .deb, both pinned; apt adds its dependencies.
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS openrgb
ADD --checksum=sha256:45d1ecf6a5d7b8e309ec6edd45a5759eac4eff14101ed210a87b88d121747d25 \
    https://codeberg.org/OpenRGB/OpenRGB/releases/download/release_1.1/openrgb_1.1_amd64_trixie_8e16de2.deb /tmp/openrgb.deb
RUN apt-get update \
 && apt-get install -y --no-install-recommends /tmp/openrgb.deb \
 && rm -rf /var/lib/apt/lists/* /tmp/openrgb.deb

FROM scratch
COPY manifest.yaml /
COPY openrgb.yaml /rootfs/usr/local/etc/containers/openrgb.yaml
COPY --from=openrgb / /rootfs/usr/local/lib/containers/openrgb/

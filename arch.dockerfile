# Independently packaged, exact official release artifact; baseline MIT provenance in docs/baseline.
ARG GO_IMAGE=golang@sha256:d545147393d9f53226bb60624f0f53a6173493c9d3eb456ec800e15b9152036e
FROM ${GO_IMAGE} AS common
USER 0
FROM common AS probe
COPY build/health.go /tmp/health.go
RUN --network=none CGO_ENABLED=0 GOTOOLCHAIN=local go build -trimpath -ldflags='-s -w' -o /health /tmp/health.go
FROM common AS fetch-amd64
ADD --checksum=sha256:dc4663edb8b1978b8a3fabc4b2fc9b0ad0e92018dd38535731960a12dd94d126 https://github.com/pocket-id/pocket-id/releases/download/v3.5.0/pocket-id_linux_amd64 /tmp/app
FROM common AS fetch-arm64
ADD --checksum=sha256:7464690c68d406ecc716f5d9706685a0977e5a3e3e06fbf54d454d8af2cbfddc https://github.com/pocket-id/pocket-id/releases/download/v3.5.0/pocket-id_linux_arm64 /tmp/app
FROM fetch-${TARGETARCH} AS assemble
RUN --network=none set -eux; mkdir -p /out/usr/local/bin /out/usr/share/licenses/app /out/etc/ssl/certs /out/tmp /tmp/unpack; chmod 1777 /out/tmp; cp /tmp/app /out/usr/local/bin/pocket-id; chmod 0755 /out/usr/local/bin/pocket-id; mkdir -p /out/pocket-id/var/uploads /out/pocket-id/var/keys /out/pocket-id/var/geolite /out/pocket-id/var/cache; cp /etc/ssl/certs/ca-certificates.crt /out/etc/ssl/certs/; printf 'root:x:0:0:root:/root:/sbin/nologin\napp:x:1000:1000:App:/app:/sbin/nologin\n' > /out/etc/passwd; printf 'root:x:0:\napp:x:1000:\n' > /out/etc/group; mkdir -p /out/app; chown -R 1000:1000 /out/app /out/pocket-id/var
COPY --from=probe /health /out/usr/local/bin/http-probe

FROM scratch
LABEL org.opencontainers.image.title="HHF pocket-id" org.opencontainers.image.version="3.5.0" org.opencontainers.image.licenses="BSD-2-Clause AND MIT"
ENV HOME=/app
COPY --from=assemble /out/ /
COPY licenses/upstream /usr/share/licenses/app/upstream-LICENSE
COPY LICENSE /usr/share/licenses/hhf-recipe/LICENSE
COPY --from=common /usr/local/go/LICENSE /usr/share/licenses/hhf-runtime/GO-LICENSE
COPY --from=common /usr/local/go/PATENTS /usr/share/licenses/hhf-runtime/GO-PATENTS
COPY --from=common /usr/share/doc/ca-certificates/copyright /usr/share/licenses/hhf-runtime/CA-CERTIFICATES-COPYRIGHT
USER 1000:1000
WORKDIR /pocket-id
ENV APP_ENV=production ANALYTICS_DISABLED=true UPLOAD_PATH=/pocket-id/var/uploads KEYS_PATH=/pocket-id/var/keys CACHE_PATH=/pocket-id/var/cache GEOLITE_DB_PATH=/pocket-id/var/cache/GeoLite2-City.mmdb DB_CONNECTION_STRING=/pocket-id/var
VOLUME ["/pocket-id/var"]
EXPOSE 1411
HEALTHCHECK --interval=5s --timeout=2s --start-period=20s CMD ["/usr/local/bin/pocket-id","healthcheck"]
ENTRYPOINT ["/usr/local/bin/pocket-id"]

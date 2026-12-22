# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2026 Marcus Quinn
#
# Orbit for Cloudron. Orbit is one Rust binary with the web app embedded. The
# binary comes from the upstream release image, pinned by its multi-arch index
# digest, so the package runs exactly what upstream released (statically linked
# against musl, so it runs on the Ubuntu-based Cloudron image). nginx in the
# container sits between Cloudron's proxy and Orbit: see nginx.conf.template.
# No BuildKit-only syntax, so Cloudron's on-server build works.

ARG ORBIT_VERSION=0.4.1
ARG ORBIT_COMMIT=17ed06ae5dcba8056c6fcec1ce4a40b1c978bed3

FROM ghcr.io/coollabsio/orbit:0.4.1@sha256:5193908ece7f08ea08e40a0c04a81a323dcd5d382b819459c43840bf7ab58dff AS orbit

FROM cloudron/base:6.0.2@sha256:3b2c72e405f6e04abd52d22fc285e08710df9e6bdaef3c1850b0c27f00d5bc7b
ARG ORBIT_VERSION
ARG ORBIT_COMMIT
LABEL org.opencontainers.image.source="https://github.com/marcusquinn/cloudron-orbit-app"

# Remove base image's unused Redis apt source (key 1DAFBC586C45B649 rotated upstream).
RUN rm -f /etc/apt/sources.list.d/*redis* \
    && apt-get update \
    && apt-get install -y --no-install-recommends nginx openssl supervisor \
    && rm -rf /var/lib/apt/lists/* /etc/nginx/sites-enabled/default

ENV PATH=/app/code/bin:$PATH

WORKDIR /app/code
COPY --from=orbit /orbit /app/code/libexec/orbit
COPY start.sh nginx.conf.template supervisord.conf /app/code/
COPY lib/ /app/code/lib/
COPY bin/ /app/code/bin/
# The symlink lets a plain `supervisorctl stop orbit` work in the Web Terminal.
RUN chmod 0755 /app/code/start.sh /app/code/bin/* /app/code/libexec/orbit \
    && chmod 0644 /app/code/lib/* /app/code/nginx.conf.template /app/code/supervisord.conf \
    && ln -sf /app/code/supervisord.conf /etc/supervisor/supervisord.conf \
    && /app/code/libexec/orbit --help > /dev/null \
    && printf '%s\n' "${ORBIT_VERSION}" > /app/code/upstream-version \
    && printf '%s\n' "${ORBIT_COMMIT}" > /app/code/upstream-commit

EXPOSE 8000
CMD ["/app/code/start.sh"]

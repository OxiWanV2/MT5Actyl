FROM debian:bookworm-slim

ARG WINE_BRANCH=staging
ARG WINE_VERSION=11.10~bookworm-1
ARG WINEHQ_KEY_SHA256=d965d646defe94b3dfba6d5b4406900ac6c81065428bf9d9303ad7a72ee8d1b8
ARG KASMVNC_VERSION=1.5.2
ARG KASMVNC_SHA256=5f4bfda43e89178782eac37ae463b1d95d16ac5e45da8b7989ec75404e764993

LABEL org.opencontainers.image.title="MetaTrader 5 pour Pterodactyl" \
      org.opencontainers.image.description="Terminal MetaTrader 5 sous Wine pour Pterodactyl."

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN export DEBIAN_FRONTEND=noninteractive \
 && dpkg --add-architecture i386 \
 && apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl \
 && install -d -m 0755 /etc/apt/keyrings \
 && curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
      --output /etc/apt/keyrings/winehq-archive.asc \
      https://dl.winehq.org/wine-builds/winehq.key \
 && echo "${WINEHQ_KEY_SHA256}  /etc/apt/keyrings/winehq-archive.asc" | sha256sum --check --strict - \
 && chmod 0644 /etc/apt/keyrings/winehq-archive.asc \
 && printf '%s\n' \
      'Types: deb' \
      'URIs: https://dl.winehq.org/wine-builds/debian' \
      'Suites: bookworm' \
      'Components: main' \
      'Architectures: amd64 i386' \
      'Signed-By: /etc/apt/keyrings/winehq-archive.asc' \
      > /etc/apt/sources.list.d/winehq.sources \
 && apt-get update \
 && apt-get install -y --no-install-recommends \
      "winehq-${WINE_BRANCH}=${WINE_VERSION}" \
      "wine-${WINE_BRANCH}=${WINE_VERSION}" \
      "wine-${WINE_BRANCH}-amd64=${WINE_VERSION}" \
      "wine-${WINE_BRANCH}-i386:i386=${WINE_VERSION}" \
      cabextract \
      fonts-dejavu-core \
      libfontconfig1 \
      libfreetype6 \
      libgnutls30 \
      libgssapi-krb5-2 \
      libkrb5-3 \
      libxcomposite1 \
      libxcursor1 \
      libxfixes3 \
      libxi6 \
      libxinerama1 \
      libxrandr2 \
      libxrender1 \
      libxxf86vm1 \
      openbox \
      openssl \
      osslsigncode \
      perl \
      procps \
      tini \
      x11-utils \
      xauth \
      xvfb \
 && curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --tlsv1.2 \
      --output /tmp/kasmvncserver.deb \
      "https://github.com/kasmtech/KasmVNC/releases/download/v${KASMVNC_VERSION}/kasmvncserver_debian_bookworm_${KASMVNC_VERSION}_amd64.deb" \
 && echo "${KASMVNC_SHA256}  /tmp/kasmvncserver.deb" | sha256sum --check --strict - \
 && apt-get install -y --no-install-recommends /tmp/kasmvncserver.deb \
 && rm -f /tmp/kasmvncserver.deb \
 && rm -f /etc/ssl/private/ssl-cert-snakeoil.key /etc/ssl/certs/ssl-cert-snakeoil.pem \
 && wine --version \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/* /tmp/* /root/.wine /root/.cache

RUN groupadd --gid 1000 container \
 && useradd --uid 1000 --gid 1000 --home-dir /home/container --create-home --shell /bin/bash container

ENV USER=container \
    HOME=/home/container \
    WINEPREFIX=/home/container/.wine \
    WINEARCH=win64 \
    WINEDEBUG=-all \
    DISPLAY=:99 \
    LANG=C.UTF-8

COPY --chown=root:root --chmod=0755 entrypoint.sh /entrypoint.sh

STOPSIGNAL SIGINT

USER container
WORKDIR /home/container

ENTRYPOINT ["/usr/bin/tini", "-g", "--"]
CMD ["/bin/bash", "/entrypoint.sh"]

FROM debian:trixie-slim AS notifications
RUN apt-get update \
    && apt-get install -y --no-install-recommends chromium dbus-x11 dunst fonts-liberation \
       nodejs node-ws openbox ruby scrot wmctrl xdotool xvfb \
    && rm -rf /var/lib/apt/lists/*

FROM notifications AS dock
RUN apt-get update \
    && apt-get install -y --no-install-recommends plank picom xdg-utils \
    && rm -rf /var/lib/apt/lists/*

FROM dock AS launcher
RUN apt-get update \
    && apt-get install -y --no-install-recommends desktop-file-utils libglib2.0-bin \
    && rm -rf /var/lib/apt/lists/*

FROM notifications AS firefox
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/playwright-browsers
ENV ENTRY_PLAYWRIGHT=/opt/playwright/node_modules/playwright
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates libnss3-tools npm openssl unzip xauth zip \
    && npm install --prefix /opt/playwright playwright@1.56.1 \
    && node /opt/playwright/node_modules/playwright/cli.js install --with-deps firefox \
    && rm -rf /var/lib/apt/lists/*

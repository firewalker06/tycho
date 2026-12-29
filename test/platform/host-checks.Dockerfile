FROM node:26.15.0-trixie-slim@sha256:162e49f454d1aae9f0eaf79a79b81d26bb1adc3f0a8d696c1edeee2247bd5ca3 AS node
FROM ruby:4.0.10@sha256:6bd28cde10af820706f11ae72cd0c7ff4574c4ff8fbe99984cd90820a5221487
COPY --from=node /usr/local/bin/node /usr/local/bin/node

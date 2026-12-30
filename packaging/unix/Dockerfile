FROM ruby:4.0.10-trixie AS build
WORKDIR /src
COPY test/runners/build_spinel.sh test/runners/
RUN ruby -v && mkdir /spinel && sh test/runners/build_spinel.sh /spinel
COPY app app
RUN /spinel/bin/spinel app/server.rb --require-gate --no-inline-hot -O 0 -o /tycho && file /tycho && ldd /tycho && readelf -V /tycho | grep 'Name:' && sha256sum /tycho
FROM scratch
COPY --from=build /tycho /

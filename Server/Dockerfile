# Build from the repo root, since the server uses the packages next to it:
#   docker build -f Server/Dockerfile -t bureau-server .
# ---- build ----
FROM swift:6.2-noble AS build
RUN apt-get update -qq && apt-get install -y -qq libsqlite3-dev && rm -rf /var/lib/apt/lists/*
WORKDIR /src
# Manifests first, so dependency resolution is cached until they change.
COPY Packages/BureauCore/Package.swift Packages/BureauCore/
COPY Packages/BureauEngine/Package.swift Packages/BureauEngine/
COPY Packages/BureauClient/Package.swift Packages/BureauClient/
COPY Packages/BureauKit/Package.swift Packages/BureauKit/
COPY Packages/GhostKit/Package.swift Packages/GhostKit/
COPY Server/Package.swift Server/Package.resolved* Server/
RUN cd Server && swift package resolve
COPY Packages Packages
COPY Server Server
RUN cd Server && swift build -c release --product BureauServer --static-swift-stdlib \
    && mkdir /staging && cp "$(swift build -c release --show-bin-path)/BureauServer" /staging/

# ---- run ----
# libcurl because BureauClient links it, for the agents' address: without it the server doesn't start at all.
FROM ubuntu:noble
RUN apt-get update -qq \
    && apt-get install -y -qq --no-install-recommends libsqlite3-0 libcurl4t64 libjemalloc2 ca-certificates tzdata \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --home-dir /data --shell /usr/sbin/nologin bureau \
    && mkdir -p /data && chown bureau:bureau /data
COPY --from=build /staging/BureauServer /usr/local/bin/BureauServer
USER bureau
WORKDIR /data
ENV PORT=8080 BUREAU_DB=/data/bureau.sqlite
EXPOSE 8080
VOLUME ["/data"]
ENTRYPOINT ["/usr/local/bin/BureauServer"]
CMD ["serve"]

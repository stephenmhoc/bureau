# What scripts/build-cli-linux.sh builds the Linux `bureau` with, for x86_64 and arm64: one file that needs no
# libraries.
# Swift's static SDK links musl, curl and BoringSSL in; SQLite isn't in it, so it's compiled here.
FROM swift:6.2.4-noble
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends curl unzip openssl && rm -rf /var/lib/apt/lists/*
RUN swift sdk install \
    https://download.swift.org/swift-6.2.4-release/static-sdk/swift-6.2.4-RELEASE/swift-6.2.4-RELEASE_static-linux-0.1.0.artifactbundle.tar.gz \
    --checksum 24bdf84495dd31a6de2eb679647c1982b747bfbfe1a2060c779d84dcecd902a4
RUN curl -fsSLo /tmp/sqlite.zip https://sqlite.org/2026/sqlite-amalgamation-3550000.zip \
    && test "$(openssl dgst -sha3-256 -r /tmp/sqlite.zip | cut -d' ' -f1)" = d1ae05ff834bde94ce8d795034d3727ea12fae09711b96703539ba580b824214 \
    && unzip -qj /tmp/sqlite.zip -d /sqlite && rm /tmp/sqlite.zip
RUN set -eu; for arch in x86_64 aarch64; do \
      sysroot=$(find / -type d -path "*static-linux*/musl-*.sdk/$arch" -not -path '/proc/*' | head -1); mkdir -p /sqlite/$arch; \
      clang --target=$arch-unknown-linux-musl --sysroot="$sysroot" -O2 -fPIC -DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_FTS5 \
        -DSQLITE_ENABLE_COLUMN_METADATA -DSQLITE_OMIT_LOAD_EXTENSION -c /sqlite/sqlite3.c -o /sqlite/$arch/sqlite3.o; \
      llvm-ar rcs /sqlite/$arch/libsqlite3.a /sqlite/$arch/sqlite3.o; \
    done; mkdir /sqlite/include; cp /sqlite/sqlite3.h /sqlite/sqlite3ext.h /sqlite/include/

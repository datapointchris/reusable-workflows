# fixtures.yml builds this image through image-build.yml twice for each
# buildx driver. The first call publishes it and writes the registry cache. The
# second, on a fresh runner, reads that cache with no github_token secret.
#
# Every RUN needs that secret, and a secret is not part of a step's cache key.
# So a step the second build runs, rather than takes from the cache, fails it.
# A cached COPY is the only way the RUN after it is cached, so it is covered
# too.
#
# The `broken` stage fails if it is built, so a call that ignores `target`
# fails.

FROM alpine:3.23@sha256:469c9ea410b9215eaee7976ba6c0639039b444be8e5d638f7abbada189971eb2 AS fixture
ARG GREETING
COPY suffix.txt /suffix.txt
RUN --mount=type=secret,id=github_token \
    test -s /run/secrets/github_token \
    && printf '%s %s\n' "$GREETING" "$(cat /suffix.txt)" > /greeting
RUN --mount=type=secret,id=github_token \
    test -s /run/secrets/github_token \
    && test -s /greeting
CMD ["cat", "/greeting"]

FROM fixture AS broken
RUN false

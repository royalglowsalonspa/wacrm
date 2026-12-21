# syntax=docker/dockerfile:1

# ---------------------------------------------------------------
# Stage 1 — install dependencies (cached until package*.json change)
# ---------------------------------------------------------------
FROM node:22.24.0-alpine3.25@sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400 AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci

# ---------------------------------------------------------------
# Stage 2 — build
#
# NEXT_PUBLIC_* values are inlined into the client bundle at build
# time, so they must be provided as build args (docker-compose.yml
# forwards them from .env.local). Server-only secrets (service role
# key, ENCRYPTION_KEY, META_APP_SECRET, ...) are read at runtime and
# must NOT be baked into the image.
# ---------------------------------------------------------------
FROM deps AS builder
WORKDIR /app
COPY . .

ARG NEXT_PUBLIC_SUPABASE_URL
ARG NEXT_PUBLIC_SUPABASE_ANON_KEY
ARG NEXT_PUBLIC_SITE_URL
ARG NEXT_PUBLIC_APP_LOCALE=en
ENV NEXT_PUBLIC_SUPABASE_URL=$NEXT_PUBLIC_SUPABASE_URL \
    NEXT_PUBLIC_SUPABASE_ANON_KEY=$NEXT_PUBLIC_SUPABASE_ANON_KEY \
    NEXT_PUBLIC_SITE_URL=$NEXT_PUBLIC_SITE_URL \
    NEXT_PUBLIC_APP_LOCALE=$NEXT_PUBLIC_APP_LOCALE \
    NEXT_TELEMETRY_DISABLED=1

RUN npm run build

# ---------------------------------------------------------------
# Stage 3 — minimal runtime (standalone output)
# ---------------------------------------------------------------
# Install only the signed Alpine libraries the musl Node.js build needs.
# Keep the APK installed database in the final image for CVE and SBOM scans.
FROM deps AS runtime-files
RUN mkdir -p /runtime/etc/apk \
    && cp -R /etc/apk/keys /runtime/etc/apk/keys \
    && apk --root /runtime --initdb --no-cache --no-scripts \
        --repository https://dl-cdn.alpinelinux.org/alpine/v3.25/main \
        add musl libgcc libstdc++ ca-certificates-bundle \
    && cp -L /etc/os-release /runtime/etc/os-release \
    && cp /etc/alpine-release /runtime/etc/alpine-release \
    && printf 'nextjs:x:65532:65532:Next.js:/app:/sbin/nologin\n' > /runtime/etc/passwd \
    && printf 'nextjs:x:65532:\n' > /runtime/etc/group \
    && install -d -m 1777 /runtime/tmp \
    && test -s /runtime/lib/apk/db/installed \
    && test ! -e /runtime/bin/busybox \
    && test ! -e /runtime/bin/sh

FROM scratch AS runner
WORKDIR /app
ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    PORT=3000 \
    HOSTNAME=0.0.0.0 \
    PATH=/usr/local/bin \
    HOME=/app

COPY --from=runtime-files /runtime/ /
COPY --from=deps /usr/local/bin/node /usr/local/bin/node
COPY --from=builder --chown=65532:65532 /app/.next/standalone ./
COPY --from=builder --chown=65532:65532 /app/.next/static ./.next/static
COPY --from=builder --chown=65532:65532 /app/public ./public
COPY --chown=65532:65532 scripts/container-health.cjs ./container-health.cjs

USER 65532:65532
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=10s --start-period=30s --retries=3 \
    CMD ["/usr/local/bin/node", "/app/container-health.cjs"]
ENTRYPOINT ["/usr/local/bin/node"]
CMD ["server.js"]

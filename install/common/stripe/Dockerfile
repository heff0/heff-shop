# Official Saleor Stripe app 2.16.9. Saleor does not publish a production image.
# Build clones saleor/apps at the pinned commit. Runtime secrets come from stripe.env.
FROM node:24.14-bookworm AS build

ARG SALEOR_APPS_REPO=https://github.com/saleor/apps.git
ARG SALEOR_APPS_COMMIT=8ab03458d51e2dd445ebdbcdab192e7244d68582

ENV HUSKY=0
ENV NEXT_TELEMETRY_DISABLED=1

RUN apt-get update \
  && apt-get install -y --no-install-recommends git ca-certificates \
  && rm -rf /var/lib/apt/lists/*

WORKDIR /src
RUN git init \
  && git remote add origin "${SALEOR_APPS_REPO}" \
  && git fetch --depth 1 origin "${SALEOR_APPS_COMMIT}" \
  && git checkout --detach FETCH_HEAD \
  && rm -rf .git

RUN corepack enable && corepack prepare pnpm@10.28.1 --activate
RUN pnpm install --frozen-lockfile

WORKDIR /src/apps/stripe
ENV NODE_ENV=production
# Placeholders so Next can load env-validated route modules at build time.
# The running container reads the real values from stripe.env.
ENV SECRET_KEY=0000000000000000000000000000000000000000000000000000000000000000
ENV DYNAMODB_MAIN_TABLE_NAME=heffshop-stripe-main
ENV AWS_REGION=localhost
ENV APL=dynamodb
RUN pnpm build

FROM node:24.14-bookworm-slim

RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates \
  && rm -rf /var/lib/apt/lists/* \
  && corepack enable \
  && corepack prepare pnpm@10.28.1 --activate

WORKDIR /src
COPY --from=build --chown=node:node /src /src

ENV NODE_ENV=production
ENV NEXT_TELEMETRY_DISABLED=1
ENV PORT=3000
ENV HOSTNAME=0.0.0.0
USER node
WORKDIR /src/apps/stripe
EXPOSE 3000
CMD ["pnpm", "exec", "next", "start", "-H", "0.0.0.0", "-p", "3000"]

# Production image for the patched Saleor Stripe app.
# Build from a clean checkout of hefftv/apps at a pinned commit:
#   docker build --build-arg APP_COMMIT=<sha> \
#     -f deploy/stripe-app/Dockerfile -t hefftv/saleor-apps-stripe:<sha> <apps-checkout>
# Runtime secrets/config come from deploy/stripe-app/.env.stripe; the APL file is
# mounted at /app/apps/stripe/.saleor-app-auth.json. Do not bake secrets here.
FROM node:24.14-bookworm AS build

ENV HUSKY=0
ENV NEXT_TELEMETRY_DISABLED=1
ENV SENTRYCLI_SKIP_DOWNLOAD=1

WORKDIR /app
COPY . /app

RUN corepack enable && corepack prepare pnpm@10.28.1 --activate
RUN pnpm install --frozen-lockfile

WORKDIR /app/apps/stripe
ENV NODE_ENV=production
# Build-time placeholders only; runtime reads real values from .env.stripe.
ENV SECRET_KEY=0000000000000000000000000000000000000000000000000000000000000000
ENV DYNAMODB_MAIN_TABLE_NAME=stripe-main-table
ENV AWS_REGION=localhost
ENV APL=file
ENV APP_API_BASE_URL=https://stripe.heff.industries
ENV APP_IFRAME_BASE_URL=https://stripe.heff.industries
ENV ALLOWED_DOMAIN_PATTERN=^https://shop\.heff\.industries/graphql/$
ARG APP_COMMIT=unknown
LABEL org.opencontainers.image.revision=$APP_COMMIT
RUN pnpm build

FROM node:24.14-bookworm-slim AS runtime

RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates \
  && rm -rf /var/lib/apt/lists/* \
  && corepack enable \
  && corepack prepare pnpm@10.28.1 --activate

WORKDIR /app
COPY --from=build --chown=node:node /app /app

ENV NODE_ENV=production
ENV NEXT_TELEMETRY_DISABLED=1
ENV PORT=3000
ENV HOSTNAME=0.0.0.0
USER node
WORKDIR /app/apps/stripe
EXPOSE 3000
CMD ["pnpm", "exec", "next", "start", "-H", "0.0.0.0", "-p", "3000"]

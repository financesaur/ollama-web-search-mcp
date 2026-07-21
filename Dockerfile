FROM ruby:3.4.8-slim AS build

ARG BUNDLER_VERSION=2.7.2

RUN apt-get update && \
    apt-get install -y --no-install-recommends build-essential git libssl-dev pkg-config && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /app

ENV BUNDLE_DEPLOYMENT=true \
    BUNDLE_FORCE_RUBY_PLATFORM=true \
    BUNDLE_PATH=/usr/local/bundle \
    BUNDLE_WITHOUT=development:test

RUN gem install bundler --version "${BUNDLER_VERSION}" --no-document

COPY Gemfile Gemfile.lock .ruby-version ./

RUN bundle install && \
    rm -rf /usr/local/bundle/cache /root/.bundle/cache

FROM ruby:3.4.8-slim

WORKDIR /app

ENV BUNDLE_DEPLOYMENT=true \
    BUNDLE_FORCE_RUBY_PLATFORM=true \
    BUNDLE_PATH=/usr/local/bundle \
    BUNDLE_WITHOUT=development:test

COPY --from=build /usr/local/bundle /usr/local/bundle
COPY Gemfile Gemfile.lock .ruby-version ./
COPY app ./app
COPY bin ./bin
COPY config ./config
COPY lib ./lib

EXPOSE 8767

CMD ["bin/http_server", "8767"]

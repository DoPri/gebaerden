# 0012 The web build goes through a proxy

Status: accepted

## Context

`signdict.org` sends no `access-control-allow-origin` header. Browsers block cross-origin requests.

## Decision

A proxy sits between the web app and `signdict.org`. It serves SignDict's API on its own origin, so no CORS header is needed, and forwards only GraphQL queries. A visitor's address, cookies and credentials stay behind. It runs as part of the containerized web deployment (see ADR 0015).

## Consequences

The web version requires backend proxying, meaning "No backend" applies only to the native apps. The proxy owner absorbs the API traffic and implements rate limiting. The proxy config duplicates the API endpoint.

Videos and thumbnails load straight from `cdn.wishlephant.com`, earlier `assets.wishlephant.com`, whichever SignDict's API names. `Content-Security-Policy` in `docker/default.conf.template` lists both. Thumbnails keep an `img` element as a fallback (`webHtmlElementStrategy: fallback`), because this host has not always sent CORS headers.

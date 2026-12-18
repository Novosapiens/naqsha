# The plugin's image, for Woodpecker's container backends: the release's one file (build/release,
# written to dist/naqsha before the build) and the tools the plugin uses.
FROM alpine:3.22
RUN apk add --no-cache bash jq git curl
COPY dist/naqsha /usr/local/bin/naqsha
ENTRYPOINT ["/usr/local/bin/naqsha"]

FROM busybox:1.37.0@sha256:5b0da975d434fb4475a57a353c505122dffbe8b066b7414a3a4391e20bc41028

COPY index.html /www/index.html

USER 65534
EXPOSE 8080

# docker compose up --wait returns once this passes.
HEALTHCHECK --interval=2s --timeout=2s --retries=15 \
  CMD wget -q -O /dev/null http://127.0.0.1:8080/ || exit 1

CMD ["httpd", "-f", "-p", "8080", "-h", "/www"]

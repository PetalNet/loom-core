# The binary is built outside the image (see README): cargo build --release,
# linked against /lib64/ld-linux-x86-64.so.2, glibc 2.34 or newer.
FROM debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e
RUN mkdir /cache && chown 65534:65534 /cache
COPY loom-preview /usr/local/bin/loom-preview
USER 65534:65534
ENV LOOM_PREVIEW_CACHE=/cache LOOM_PREVIEW_LISTEN=0.0.0.0:8080
VOLUME /cache
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/loom-preview"]

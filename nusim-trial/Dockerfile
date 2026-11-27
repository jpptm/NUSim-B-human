# Throwaway build environment for trying B-Human's Booster app natively on x86_64.
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential ca-certificates ccache clang cmake curl git git-lfs libasound2-dev libssl-dev lld ninja-build gdb \
    python3 \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /work

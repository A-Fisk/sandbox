FROM ubuntu:24.04

# Install system dependencies with minimal package set
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    dnsutils \
    procps \
    && rm -rf /var/lib/apt/lists/*

# Create non-root user with explicit UID/GID for security
ARG UID=10000
ARG GID=10001
RUN groupadd --gid ${GID} sandbox \
    && useradd --uid ${UID} --gid ${GID} --no-create-home --shell /bin/bash sandbox

# Set up workspace and permissions
WORKDIR /workspace
RUN chown ${UID}:${GID} /workspace

# Switch to non-root user for runtime security
USER ${UID}:${GID}

# Default command for interactive usage
CMD ["/bin/bash"]
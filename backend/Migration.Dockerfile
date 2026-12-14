FROM postgres:16-bookworm
ARG TARGETARCH
ARG AWS_CLI_VERSION=2.43.5
RUN apt-get update && apt-get install -y --no-install-recommends python3 curl unzip ca-certificates \
    && rm -rf /var/lib/apt/lists/*
RUN if [ "$TARGETARCH" = "amd64" ]; then aws_arch=x86_64; else aws_arch=aarch64; fi \
    && curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${aws_arch}-${AWS_CLI_VERSION}.zip" -o /tmp/awscliv2.zip \
    && unzip -q /tmp/awscliv2.zip -d /tmp \
    && /tmp/aws/install \
    && rm -rf /tmp/aws /tmp/awscliv2.zip
WORKDIR /migration
COPY backend/migration/import_project.py ./import_project.py
COPY scripts/aws_migration_bundle.py ./aws_migration_bundle.py
COPY backend/migrations ./migrations
USER postgres
ENTRYPOINT ["python3", "/migration/import_project.py"]

FROM eclipse-temurin:8-jre-jammy

ENV DEBIAN_FRONTEND=noninteractive \
    DISPLAY=:1 \
    XVFB_WHD=1280x1024x24 \
    VNC_PORT=5900 \
    NOVNC_PORT=6080 \
    VNC_PASSWORD=ChangeMe8 \
    VNC_DISABLE_AUTH=0 \
    KVM_PORT=555 \
    IPMI_HOST=192.168.10.86 \
    IPMI_USER=admin \
    IPMI_PASS=admin \
    JVIEWER_LAUNCH_TIMEOUT=30 \
    AUTO_LAUNCH=0 \
    OWS_HOME=/opt/OpenWebStart

# Install XFCE4 desktop, Firefox browser, noVNC, and tools
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        dbus-x11 \
        file \
        gnupg \
        iproute2 \
        iputils-ping \
        libxext6 \
        libxi6 \
        libxrender1 \
        libxtst6 \
        mousepad \
        net-tools \
        novnc \
        procps \
        python3 \
        python3-websockify \
        unzip \
        wget \
        x11vnc \
        xauth \
        xfce4 \
        xfce4-terminal \
        xterm \
        xvfb \
    # Install Firefox from Mozilla's official APT repository
    && install -d -m 0755 /etc/apt/keyrings \
    && curl -fsSL https://packages.mozilla.org/apt/repo-signing-key.gpg \
        -o /etc/apt/keyrings/packages.mozilla.org.asc \
    && echo "deb [signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] https://packages.mozilla.org/apt mozilla main" \
        > /etc/apt/sources.list.d/mozilla.list \
    && printf 'Package: *\nPin: origin packages.mozilla.org\nPin-Priority: 1000\n' \
        > /etc/apt/preferences.d/mozilla \
    && apt-get update \
    && apt-get install -y --no-install-recommends firefox \
    && rm -rf /var/lib/apt/lists/*

# Install OpenWebStart (JNLP launcher — replacement for Java Web Start)
ARG OWS_VERSION=1.13.0
ARG OWS_DEB_URL=https://github.com/karakun/OpenWebStart/releases/download/v${OWS_VERSION}/OpenWebStart_linux_1_13_0.deb
RUN curl -fsSL -o /tmp/ows.deb "${OWS_DEB_URL}" \
    && dpkg -i /tmp/ows.deb || true \
    && apt-get install -f -y --no-install-recommends \
    && rm -f /tmp/ows.deb \
    && ln -sf /opt/OpenWebStart/javaws /usr/local/bin/javaws \
    # Symlink the container JVM into /usr/lib/jvm so OWS JVM Manager can find it
    && mkdir -p /usr/lib/jvm \
    && ln -sf /opt/java/openjdk /usr/lib/jvm/temurin-8 \
    && javaws --version 2>&1 || echo "OpenWebStart installed (version check may require display)"

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY launch-jviewer.sh /usr/local/bin/launch-jviewer.sh
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/launch-jviewer.sh

EXPOSE 5900 6080

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

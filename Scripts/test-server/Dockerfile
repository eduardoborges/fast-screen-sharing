FROM debian:trixie-slim
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      tigervnc-standalone-server tigervnc-tools x11vnc \
      xfce4 xfce4-terminal dbus-x11 x11-xserver-utils \
      fonts-dejavu-core ca-certificates desktop-base mousepad xclip \
 && rm -rf /var/lib/apt/lists/*
COPY start.sh /start.sh
RUN chmod +x /start.sh
EXPOSE 5901 5902 5903
CMD ["/start.sh"]

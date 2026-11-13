#!/bin/sh
# One XFCE desktop served three ways:
#   5901  TigerVNC (Xvnc), VNC password: Tight, ZRLE, Hextile, RRE, CopyRect, Raw
#   5902  x11vnc on the same display, VNC password: adds Zlib and CoRRE
#   5903  x11vnc without authentication
set -e
PASSWORD="${VNC_PASSWORD:-testpass}"
mkdir -p /root/.vnc
echo "$PASSWORD" | vncpasswd -f > /root/.vnc/passwd
chmod 600 /root/.vnc/passwd

# A restarted container still has the old X lock in /tmp, and Xvnc won't start while it's there.
rm -f /tmp/.X1-lock /tmp/.X11-unix/X1
Xvnc :1 -geometry "${GEOMETRY:-1440x900}" -depth 24 -rfbport 5901 \
  -SecurityTypes VncAuth -PasswordFile /root/.vnc/passwd -AlwaysShared &
sleep 2
DISPLAY=:1 dbus-launch --exit-with-session startxfce4 >/tmp/xfce.log 2>&1 &
sleep 4
DISPLAY=:1 xfce4-terminal --geometry 90x26+80+70 >/dev/null 2>&1 &
x11vnc -display :1 -rfbport 5902 -rfbauth /root/.vnc/passwd -forever -shared -quiet >/tmp/x11vnc-auth.log 2>&1 &
x11vnc -display :1 -rfbport 5903 -nopw -forever -shared -quiet >/tmp/x11vnc-open.log 2>&1 &
wait

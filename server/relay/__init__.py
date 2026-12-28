"""HA Relay demo server.

An application-layer relay between a self-owned Android app and Home
Assistant OS add-ons.  Each HAOS device keeps one outbound WebSocket to this
server; the Android app talks to the server over authenticated HTTPS REST.
"""

__version__ = "0.1.0"

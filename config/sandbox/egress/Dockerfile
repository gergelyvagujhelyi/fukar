# Allowlisting HTTP(S) proxy: pi's only way to the internet, and only to package servers.
# The allowed hosts come from the profile: run.sh builds with --build-context allow=profiles/<name>.
FROM alpine:3.22
RUN apk add --no-cache tinyproxy
COPY tinyproxy.conf /etc/tinyproxy/tinyproxy.conf
COPY --from=allow allow.txt /etc/tinyproxy/allow.txt
USER nobody
EXPOSE 8888
ENTRYPOINT ["tinyproxy", "-d", "-c", "/etc/tinyproxy/tinyproxy.conf"]

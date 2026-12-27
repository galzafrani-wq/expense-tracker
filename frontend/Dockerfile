# Unprivileged nginx runs as non-root and listens on 8080
FROM nginxinc/nginx-unprivileged:1.27-alpine
ENV BACKEND_URL=http://backend:8000
# Files in /etc/nginx/templates are passed through envsubst into /etc/nginx/conf.d at startup
COPY default.conf.template /etc/nginx/templates/default.conf.template
COPY index.html app.js /usr/share/nginx/html/
EXPOSE 8080

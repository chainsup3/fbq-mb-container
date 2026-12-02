worker_processes 1;
error_log /dev/stderr warn;
pid /run/nginx.pid;
events { worker_connections 256; }
http {
  access_log off;
  client_max_body_size 0;
  proxy_request_buffering off;
  proxy_buffering off;
  proxy_read_timeout 3600s;
  proxy_send_timeout 3600s;
  map $http_upgrade $conn_upgrade { default upgrade; '' close; }
  map $http_x_forwarded_proto $fwd_proto { default $http_x_forwarded_proto; '' $scheme; }
  server {
    listen __PORT__ default_server;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $fwd_proto;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection $conn_upgrade;
    location = /mb { return 308 /mb/; }
    location /mb/ { proxy_pass http://127.0.0.1:8090/; }
    location / { proxy_pass http://127.0.0.1:8081; }
  }
}

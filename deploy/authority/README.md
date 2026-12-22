# Authority server on an Oracle Cloud VM

The authority server (`tool/supabase_authority.dart`, see
[doc/multiplayer.md](../../doc/multiplayer.md)) runs games on one server.
The app no longer connects to it; the image is kept to build by hand. It is
distroless: the native executable from `dart compile exe` on `gcr.io/distroless/base-debian13:nonroot`
(glibc and CA certificates, no shell), about 15 MB.

```
Supabase Edge Function ──HTTPS──► Caddy :443 ──► authority :8081 (not published)
```

## Image

CI does not build it. By hand:

```
docker build -t tichu-authority .
docker run --rm -p 8081:8081 -e TICHU_AUTHORITY_PROXY_SECRET=dev tichu-authority
curl -H 'x-tichu-proxy-secret: dev' localhost:8081/health
```

The image sets `TICHU_SUPABASE_AUTHORITY_HOST=0.0.0.0`, port 8081 and
`TICHU_GAME_RECORDS_DIR=/data/game_records` (used without
`SUPABASE_DB_URL`; mount a volume on `/data`).

## One-time VM setup

An Ampere A1 shape (arm64, Always Free): CI publishes only arm64. Ubuntu
24.04 is assumed below.

1. **Open ports 80 and 443.** In the VCN's security list (or the
   instance's network security group) add ingress rules for TCP 80, TCP 443
   and UDP 443 from `0.0.0.0/0`. Oracle's Ubuntu images also reject them in
   the VM's own firewall:

   ```
   sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 80 -j ACCEPT
   sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 443 -j ACCEPT
   sudo iptables -I INPUT 6 -m state --state NEW -p udp --dport 443 -j ACCEPT
   sudo netfilter-persistent save
   ```

2. **Install Docker** with the compose plugin:

   ```
   curl -fsSL https://get.docker.com | sudo sh
   sudo usermod -aG docker $USER   # log in again afterwards
   ```

3. **A DNS name** pointing at the VM's public IP. Without a domain,
   `<ip-with-dashes>.sslip.io` resolves to the IP (e.g. `129-151-1-2.sslip.io`).

4. **Registry access.** GHCR packages start private: either make
   `tichu-authority` public (GitHub → Packages → tichu-authority → Package
   settings), or log in on the VM with a token that has `read:packages`:

   ```
   echo <token> | docker login ghcr.io -u mariogini --password-stdin
   ```

5. **Copy this directory** to the VM (`compose.yaml`, `Caddyfile`,
   `.env.example`) and create the configuration:

   ```
   mkdir -p ~/tichu && cd ~/tichu   # with the three files in it
   cp .env.example .env && chmod 600 .env
   openssl rand -hex 32             # the proxy secret
   nano .env
   ```

6. **Start it:**

   ```
   docker compose up -d
   curl -H "x-tichu-proxy-secret: <secret>" https://<domain>/health
   ```

   `{"status":"ok"}` means Caddy has its certificate and the authority runs.

7. **Point the Edge Function at it:**

   ```
   supabase secrets set \
     TICHU_AUTHORITY_URL=https://<domain> \
     TICHU_AUTHORITY_PROXY_SECRET=<secret>
   ```

## Updates

```
cd ~/tichu
docker compose pull && docker compose up -d
```

This gets the image last pushed to `ghcr.io/mariogini/tichu-authority`. To
update it, build for the VM and push it from the repository:

```
docker buildx build --platform linux/arm64 \
  -t ghcr.io/mariogini/tichu-authority:develop --push .
```

Open lobbies and running matches live in memory: a restart ends them
(finished and running games stay recorded). To pin or roll back, set
`TICHU_AUTHORITY_TAG=sha-<short commit>` in `.env`.

Logs: `docker compose logs -f authority`.

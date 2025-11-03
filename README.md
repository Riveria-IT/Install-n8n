<h1 align="center">🚀 n8n One-Command Installer</h1>
<p align="center">
  <img src="https://n8n.io/favicon-96x96.png" width="80" alt="n8n logo"><br>
  <b>Fully automated n8n setup with Docker, PostgreSQL, Redis & optional HTTPS (Caddy + Let's Encrypt)</b><br>
  <sub>Developed & maintained by <a href="https://github.com/Riveria-IT" target="_blank">Riveria-IT</a></sub>
</p>

---

## 🌟 Features

✅ One-command installation on **Ubuntu 22.04 / 24.04** and **Debian 12**  
✅ Automatically configures **local (HTTP)** or **domain + HTTPS (Caddy)** modes  
✅ Creates **Docker + Compose**, **PostgreSQL**, **Redis**, and **Caddy** automatically  
✅ Generates a secure `.env` file with encryption key  
✅ Supports **Queue Mode** (Redis) for production performance  
✅ Fully persistent in `/opt/n8n/data`  
✅ Zero manual setup – everything automated  

---

## ⚡ Quick Install

Run this command on a fresh server:

```bash
sudo apt update && sudo apt install -y wget && wget -O install_n8n.sh https://raw.githubusercontent.com/Riveria-IT/Install-n8n/main/install_n8n.sh && sudo bash install_n8n.sh
```

💡 The script is **interactive** – it asks for your domain, port, and database credentials, then installs everything automatically.

---

## 🧰 Requirements

| Requirement | Description |
|--------------|-------------|
| 🧱 System | Ubuntu 22.04 / 24.04 or Debian 12 |
| 🌐 Internet | Required for Docker downloads and Let's Encrypt |
| 🔑 Root Access | Needed for Docker installation |
| 🔒 Ports | 80 + 443 open if HTTPS/domain is used |

---

## 🧩 Installation Modes

| Mode | Description |
|------|--------------|
| **Local** | No HTTPS – available via `http://<IP>:5678` |
| **Domain + HTTPS** | Automatic SSL setup via Caddy + Let's Encrypt. Certificates are auto-renewed. |

---

## 📁 Folder Structure

```bash
/opt/n8n/
├── compose/
│   ├── docker-compose.yml
│   ├── docker-compose.override.yml
│   └── Caddyfile
└── data/
    ├── n8n/
    ├── postgres/
    ├── redis/
    └── caddy/
```

---

## 🧾 Useful Commands

```bash
cd /opt/n8n/compose

# Show running services
docker compose ps

# View logs
docker compose logs -f n8n

# Restart n8n
docker compose restart n8n

# Update to latest version
docker compose pull && docker compose up -d
```

---

## 🧠 Notes

- The first user is created via the **Invite page** when you open n8n for the first time.  
- Your `.env` file includes the generated `N8N_ENCRYPTION_KEY`.  
- Backups are stored in `/opt/n8n/data`.  
- Caddy automatically renews SSL certificates.  

---

## 💬 Support

For issues or improvements:  
📧 **support@riveria-it.ch**  
🌐 **[www.riveria-it.ch](https://www.riveria-it.ch)**  

---

<p align="center">
  <sub>Made with ❤️ by <a href="https://github.com/Riveria-IT" target="_blank">Riveria-IT</a></sub><br>
  <sub>Automate everything — the smart way.</sub>
</p>

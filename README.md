# LocalGPT Prime

Local tool-calling GPT powered by **Azure OpenAI** (GPT-5.4 / 5.3 / 5.2 / 5.1), with **LDAP login**, **code execution**, and **downloadable file generation** (code, PDF, DOCX, PPTX, XLSX, CSV, JSON, ZIP, and more) on **Linux**.

---

## What you are building

A chat application where the model can call backend tools to:

1. **Create files** the user can download (like Claude / ChatGPT artifacts).
2. **Run code** in an isolated environment and return stdout/stderr plus a download link.
3. **Bundle multiple files** into a ZIP the user can download.
4. **Authenticate users** via LDAP and serve files only to the owner.

```
┌─────────────┐     LDAP      ┌──────────────┐     tools      ┌─────────────────┐
│   Browser   │ ────────────► │  FastAPI API │ ─────────────► │ Azure OpenAI    │
│  (React)    │ ◄──────────── │  + sessions  │ ◄───────────── │ (GPT-5.x)       │
└─────────────┘   download    └──────┬───────┘   tool results └─────────────────┘
                                     │
                    ┌────────────────┼────────────────┐
                    ▼                ▼                ▼
              /data/users/    Docker sandbox    Nginx (optional)
              {ldap_uid}/       code runner       static /files
```

---

## Phase plan

### Phase 1 — Core API + Azure OpenAI tool calling

| Step | Task |
|------|------|
| 1.1 | FastAPI app with `/chat` streaming endpoint |
| 1.2 | Azure OpenAI client (`openai` SDK) with deployment per model |
| 1.3 | Define tool schemas the model can call (see **Tool catalog** below) |
| 1.4 | Tool dispatcher: model returns `tool_calls` → backend executes → returns `tool` messages |
| 1.5 | Conversation + file metadata stored per LDAP user |

**Environment variables (`.env`):**

```bash
AZURE_OPENAI_ENDPOINT=https://<resource>.openai.azure.com/
AZURE_OPENAI_API_KEY=<key>
AZURE_OPENAI_API_VERSION=2024-12-01-preview
AZURE_OPENAI_DEPLOYMENT_GPT54=gpt-5.4
AZURE_OPENAI_DEPLOYMENT_GPT53=gpt-5.3
AZURE_OPENAI_DEPLOYMENT_GPT52=gpt-5.2
AZURE_OPENAI_DEPLOYMENT_GPT51=gpt-5.1

LDAP_SERVER=ldap://ldap.example.com
LDAP_BASE_DN=dc=example,dc=com
LDAP_BIND_DN=cn=service,dc=example,dc=com
LDAP_BIND_PASSWORD=<secret>

FILE_STORAGE_ROOT=/var/localgpt/files
FILE_TTL_HOURS=24
JWT_SECRET=<long-random-secret>
```

---

### Phase 2 — LDAP authentication

| Step | Task |
|------|------|
| 2.1 | `POST /auth/login` — bind against LDAP with user credentials |
| 2.2 | On success, issue signed JWT (or session cookie) containing `ldap_uid`, `display_name`, `groups` |
| 2.3 | Middleware on all `/chat` and `/files/*` routes validates token |
| 2.4 | Per-user storage path: `{FILE_STORAGE_ROOT}/{ldap_uid}/{session_id}/` |

**Libraries:** `ldap3`, `python-jose`, `passlib`

**LDAP flow:**

```
User → POST /auth/login {username, password}
     → ldap3 bind as user@domain
     → search user DN + groups
     → JWT with sub=ldap_uid
     → all file paths scoped to sub
```

---

### Phase 3 — File creation & download (all ASCII / document types)

#### Storage layout (Linux)

```text
/var/localgpt/files/
  └── alice/
        └── sess_abc123/
              ├── main.py
              ├── output.txt
              ├── report.pdf
              └── bundle.zip
```

#### Download endpoint

```text
GET /api/files/{file_id}/download
Authorization: Bearer <jwt>
```

- `file_id` is an opaque UUID stored in DB/metadata JSON — **never** expose raw paths.
- Backend resolves `file_id` → path, checks `owner == jwt.sub`, returns `FileResponse`.
- Set `Content-Disposition: attachment; filename="..."` for browser download.

#### Optional: Nginx direct file serving (large files)

For production, put Nginx in front and use `X-Accel-Redirect` so FastAPI authorizes, Nginx serves bytes:

```nginx
location /protected/ {
    internal;
    alias /var/localgpt/files/;
}
```

FastAPI returns header: `X-Accel-Redirect: /protected/alice/sess_abc123/report.pdf`

---

### Phase 4 — Code execution

| Step | Task |
|------|------|
| 4.1 | **Recommended:** Docker sandbox per execution (network off, memory/CPU limits, timeout) |
| 4.2 | Mount only the user's session directory read-write into container |
| 4.3 | Capture stdout, stderr, exit code, runtime |
| 4.4 | Register generated output files as downloadable artifacts |
| 4.5 | Return execution summary + download links in chat |

**Libraries:** `docker`, `psutil`

**Sandbox image:** build from `requirements-sandbox.txt` (numpy, pandas, etc. inside container only).

**Safety rules:**

- No host network in sandbox (`network_mode=none` or custom bridge with egress denied).
- Max runtime: 30–120 seconds.
- Max output size: 1–5 MB.
- Allowed interpreters: `python3`, `node`, `bash` (whitelist).
- Never `eval` model output on the host without sandbox.

---

### Phase 5 — Multi-file ZIP

When the user asks for a project or multiple files:

1. Model calls `write_file` repeatedly (or `write_files` batch tool).
2. Model calls `create_zip` with list of `file_id`s and archive name.
3. Backend uses stdlib `zipfile` → new downloadable `bundle.zip`.

---

### Phase 6 — Frontend

| Feature | Implementation |
|---------|----------------|
| Chat UI | React / Next.js or plain HTML + SSE |
| File cards | Show filename, size, type icon, **Download** button |
| Code blocks | Syntax highlight + "Download" + "Run output" panel |
| ZIP | Single download button |
| Auth | Login form → store JWT in httpOnly cookie |

**Download link format in API responses:**

```json
{
  "type": "artifact",
  "files": [
    {
      "file_id": "f8a2...",
      "name": "analysis.py",
      "mime_type": "text/x-python",
      "size_bytes": 2048,
      "download_url": "/api/files/f8a2.../download"
    }
  ]
}
```

---

### Phase 7 — Linux deployment

```bash
# 1. System packages (Ubuntu/Debian)
sudo apt update
sudo apt install -y python3.12 python3.12-venv python3-pip \
  docker.io nginx libldap2-dev libsasl2-dev \
  libcairo2 libpango-1.0-0 libgdk-pixbuf2.0-0  # WeasyPrint PDF deps

# 2. App user & storage
sudo useradd -r -s /bin/false localgpt
sudo mkdir -p /var/localgpt/files
sudo chown localgpt:localgpt /var/localgpt/files

# 3. Python env
cd /opt/localgpt_prime
python3.12 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

# 4. Systemd service
sudo cp deploy/localgpt.service /etc/systemd/system/
sudo systemctl enable --now localgpt

# 5. Nginx reverse proxy
sudo cp deploy/nginx-localgpt.conf /etc/nginx/sites-available/localgpt
sudo ln -s /etc/nginx/sites-available/localgpt /etc/nginx/sites-enabled/
sudo nginx -t && sudo systemctl reload nginx
```

**Cron cleanup** (delete files older than `FILE_TTL_HOURS`):

```bash
0 * * * * /opt/localgpt_prime/.venv/bin/python -m app.jobs.cleanup_files
```

---

## Tool catalog (Azure OpenAI function calling)

Register these tools with the model. Each tool writes metadata the frontend can render as download cards.

| Tool | Purpose | Output |
|------|---------|--------|
| `write_file` | Create any text file (.py, .js, .json, .csv, .md, .yaml, .sql, .sh, .html, .xml, …) | `file_id`, `download_url` |
| `write_files` | Batch create multiple text files | list of artifacts |
| `generate_pdf` | PDF from Markdown/HTML/text | `file_id` (reportlab / weasyprint) |
| `generate_docx` | Word document | `file_id` (python-docx) |
| `generate_pptx` | PowerPoint | `file_id` (python-pptx) |
| `generate_xlsx` | Excel from rows/columns or CSV-like data | `file_id` (openpyxl / xlsxwriter) |
| `generate_csv` | CSV from tabular data | `file_id` (csv stdlib or pandas) |
| `generate_json` | Structured JSON file | `file_id` |
| `generate_image` | PNG chart/diagram | `file_id` (matplotlib / Pillow) |
| `run_code` | Execute code in sandbox | stdout, stderr, exit_code, output files |
| `create_zip` | Zip multiple `file_id`s | `file_id` for `.zip` |
| `list_files` | List session artifacts | filenames + download URLs |

### Example tool schema (`write_file`)

```json
{
  "type": "function",
  "function": {
    "name": "write_file",
    "description": "Create a downloadable text file for the user.",
    "parameters": {
      "type": "object",
      "properties": {
        "filename": { "type": "string", "description": "e.g. main.py" },
        "content": { "type": "string", "description": "Full file contents" },
        "language": { "type": "string", "description": "Optional hint: python, json, csv" }
      },
      "required": ["filename", "content"]
    }
  }
}
```

### Chat loop (simplified)

```python
messages = [{"role": "user", "content": user_prompt}]
while True:
    response = client.chat.completions.create(
        model=deployment,
        messages=messages,
        tools=TOOL_SCHEMAS,
        tool_choice="auto",
    )
    msg = response.choices[0].message
    messages.append(msg)
    if not msg.tool_calls:
        break
    for call in msg.tool_calls:
        result = execute_tool(call, user_id=ldap_uid, session_id=session_id)
        messages.append({
            "role": "tool",
            "tool_call_id": call.id,
            "content": json.dumps(result),
        })
return messages[-1].content, collected_artifacts
```

---

## Library reference by file type

| Format | Primary library | Pip package | Notes |
|--------|-----------------|-------------|-------|
| `.py`, `.js`, `.ts`, `.sh`, `.sql`, `.html`, `.xml`, `.txt`, `.md`, `.yaml` | stdlib + `write_file` tool | — | Pure text write |
| `.json` | `json` stdlib | — | Validate before write |
| `.csv` | `csv` or `pandas` | `pandas` | |
| `.xlsx` | `openpyxl` or `xlsxwriter` | `openpyxl`, `xlsxwriter` | |
| `.docx` | `python-docx` | `python-docx` | |
| `.pptx` | `python-pptx` | `python-pptx` | |
| `.pdf` (simple) | `reportlab` or `fpdf2` | `reportlab`, `fpdf2` | Fast, programmatic |
| `.pdf` (from HTML/MD) | `weasyprint` | `weasyprint` | Needs Cairo/Pango on Linux |
| `.png` / charts | `matplotlib`, `Pillow` | `matplotlib`, `Pillow` | |
| `.zip` | `zipfile` stdlib | — | |
| Code execution | `docker` | `docker` | Isolated runner |
| LDAP auth | `ldap3` | `ldap3` | Pure Python, no libldap compile on Windows; on Linux both work |
| Azure OpenAI | official SDK | `openai` | Tool calling supported |
| API server | `fastapi` + `uvicorn` / `gunicorn` | `fastapi`, `uvicorn`, `gunicorn` | |

### GitHub-only / optional extras

| Need | Source | When to use |
|------|--------|-------------|
| Richer PDF templates | [Jinja2](https://github.com/pallets/jinja) (pip) | HTML → PDF pipelines |
| DOCX templates | [docxtpl](https://github.com/elapouya/docxtpl) | `pip install docxtpl` |
| PPTX templates | [python-pptx-template](https://github.com/scanny/python-pptx) | Branded slides |
| Safer in-process Python | [RestrictedPython](https://github.com/zopefoundation/RestrictedPython) | Only if you skip Docker (not recommended) |
| Office → PDF convert | [LibreOffice headless](https://github.com/LibreOffice/core) | System package `libreoffice`, not pip |

---

## Install Python packages

```bash
cd /Users/kiran/Documents/localgpt_prime   # or /opt/localgpt_prime on server

python3 -m venv .venv
source .venv/bin/activate

pip install --upgrade pip setuptools wheel
pip install -r requirements.txt
```

**Sandbox image (for code execution):**

```bash
docker build -t localgpt-sandbox:latest -f deploy/Dockerfile.sandbox .
```

---

## Suggested project structure (next implementation step)

```text
localgpt_prime/
├── app/
│   ├── main.py                 # FastAPI entry
│   ├── auth/ldap.py            # LDAP login
│   ├── azure/client.py         # Azure OpenAI wrapper
│   ├── tools/                  # Tool implementations
│   │   ├── write_file.py
│   │   ├── run_code.py
│   │   ├── generate_pdf.py
│   │   ├── generate_office.py
│   │   └── create_zip.py
│   ├── files/storage.py        # Per-user paths, file_id registry
│   ├── files/download.py       # Authorized FileResponse
│   ├── sandbox/docker_runner.py
│   └── jobs/cleanup_files.py
├── deploy/
│   ├── localgpt.service
│   ├── nginx-localgpt.conf
│   └── Dockerfile.sandbox
├── requirements.txt
├── requirements-sandbox.txt
└── README.md
```

---

## Security checklist

- [ ] LDAP bind over TLS (`use_ssl=True` in `ldap3`)
- [ ] JWT in httpOnly cookie; short expiry + refresh
- [ ] `file_id` indirection — no path traversal
- [ ] Code runs only in Docker sandbox
- [ ] File TTL cleanup cron
- [ ] Per-user quotas (disk MB, files per session)
- [ ] Rate limit `/chat` and `/files/download`
- [ ] Audit log: who created/downloaded which file

---

## Quick start (after implementation)

```bash
source .venv/bin/activate
uvicorn app.main:app --host 0.0.0.0 --port 8000
```

Login → chat → ask: *"Write a Python script that prints primes up to 100, run it, and give me the .py file"* → you should see run output + download link.

---

## Next steps

1. Scaffold `app/` with FastAPI + LDAP + one tool (`write_file`).
2. Add Azure OpenAI chat loop with tool calling.
3. Add `run_code` Docker sandbox.
4. Add document generators (PDF, DOCX, XLSX, PPTX).
5. Add `create_zip` + frontend download cards.
6. Deploy on Linux with systemd + Nginx.

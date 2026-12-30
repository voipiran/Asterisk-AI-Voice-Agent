# VoIPiran customization layer for AVA

این پوشه لایهٔ سفارشی‌سازی ما روی پروژهٔ بالادستی
[AVA AI Voice Agent](https://github.com/hkjarral/AVA-AI-Voice-Agent-for-Asterisk)
است. کد بالادستی دست‌نخورده می‌ماند و همهٔ تغییرات ما (نصب ایزابل، تنظیمات،
تغییرات وب و اسکریپت‌ها) فقط داخل پوشهٔ `voipiran/` نگهداری می‌شود.

## شاخه‌ها (Branches)

| شاخه | نقش | قاعده |
|---|---|---|
| `main` | آینهٔ دقیق `upstream/main` | فقط fast-forward؛ هیچ commit سفارشی روی آن نمی‌گذاریم. |
| `voipiran` | شاخهٔ کاری ما | کد upstream + پوشهٔ `voipiran/` (فقط افزودنی). همهٔ کارها اینجا انجام می‌شود. |

هر بار که upstream آپدیت می‌دهد، `main` را به‌روز و بعد `upstream/main` را داخل
`voipiran` merge می‌کنیم. چون فایل‌های ما فقط داخل `voipiran/` هستند، merge
هیچ تعارضی با کد upstream ندارد مگر اینکه خودمان فایلی از upstream را با
overlay/patch تغییر داده باشیم (که آن هم در overlay/patch ثبت می‌شود).

## ساختار پوشه

```
voipiran/
├── AGENTS.md                 # راهنمای مخصوص هوش مصنوعی‌ها (اول این را بخوانید)
├── README.md                 # همین فایل
├── install/
│   ├── install-issabel.sh           # نصب‌کنندهٔ اصلی روی ایزابل (بدون سؤال)
│   ├── ensure-docker-build-tools.sh # ارتقای Compose/Buildx در مسیر /usr/local
│   ├── sync-admin-password.sh       # همگام‌سازی رمز ادمین از پنل Connect (/etc/issabel.conf)
│   └── issabel-ari-setup.sh         # آماده‌سازی ARI و Dialplan روی ایزابل (با backup)
├── overlay/                  # فایل‌های کامل که جای فایل‌های upstream را می‌گیرند
├── patches/                  # پچ‌های کوچک روی فایل‌های upstream (*.patch)
│                             #   0001: نصب غیرتعاملی و بدون مدل آفلاین
│                             #   0002: استفاده از Buildx/Compose آماده در build admin_ui
│                             #   0003: پذیرش bcrypt لاراول و رمز مشترک پنل Connect
├── config/                   # نمونهٔ تنظیمات سایت (بدون رمز واقعی)
├── scripts/
│   ├── apply-custom.sh       # اعمال/برگرداندن overlay + patches روی یک checkout
│   ├── sync-upstream.sh      # به‌روزرسانی از upstream روی سیستم توسعه
│   ├── rebuild-ava.sh        # build/restart سرویس‌های AVA
│   └── update-server.sh      # به‌روزرسانی سرور از fork + اعمال overlay + rebuild
├── docs/
│   ├── issabel-notes.md      # نکات و نتیجهٔ بررسی ایزابل
│   └── deployment-log.md     # گزارش نصب/تغییرات روی سرور
└── .state/                   # (ignored) وضعیت overlay اعمال‌شده روی checkout
```

## نصب روی ایزابل

پیش‌نیاز: شاخهٔ `voipiran` روی fork شما (`origin`) push شده باشد.

```bash
# روی سرور ایزابل به‌عنوان root
git clone --branch voipiran https://github.com/voipiran/Asterisk-AI-Voice-Agent.git /opt/voipiran-ava
cd /opt/voipiran-ava
sudo bash voipiran/install/install-issabel.sh --dir /opt/voipiran-ava
```

اسکریپت کاملاً بدون سؤال اجرا می‌شود و این کارها را انجام می‌دهد:
1. بررسی root، تشخیص ایزابل/سیستم‌عامل و نصب پیش‌نیازها (`git`, `python3`, ...).
2. کلون یا استفادهٔ مجدد از checkout در مسیر `--dir` (پیش‌فرض `/opt/voipiran-ava`).
3. اعمال `overlay/` و `patches/` با `scripts/apply-custom.sh`.
4. اجرای `preflight.sh --apply-fixes --force` پروژه (نصب Docker در صورت نبود، ساخت `.env`).
5. بررسی سازگاری Docker Compose/Buildx و نصب نسخه‌های جدیدتر در
   `/usr/local/lib/docker/cli-plugins` در صورت نیاز (روی Rocky 8 / Issabel 5 لازم است).
6. تنظیم مقادیر مخصوص ایزابل در `.env` (`HOST_PROJECT_ROOT`, `ASTERISK_UID/GID`,
   `AVA_BOT_ENABLED=false`) و پیکربندی خودکار ARI/Dialplan با `issabel-ari-setup.sh`.
7. **رمز مشترک ادمین**: هش bcrypt کاربر `admin` را از دیتابیس پنل Connect
   (`voipiran.users`، با رمز root دیتابیس از `/etc/issabel.conf`) برمی‌دارد و در
   `config/users.json` می‌نویسد؛ بنابراین رمز ورود Admin UI همان رمز ادمین پنل
   اصلی روی پورت ۹۰۰۰ است و رمز یک‌بارمصرف ساخته نمی‌شود.
8. اجرای غیرتعاملی `./install.sh` با پیش‌فرض‌ها: pipeline برابر `openai_realtime`،
   **بدون نصب مدل‌های آفلاین/محلی** (`AVA_LOCAL_AI_SETUP=0`)، بدون CLI و بدون AVA Bot؛
   نوشتن `config/ai-agent.local.yaml` و build/اجرای `admin_ui` و `ai_engine`.
9. نمایش خلاصهٔ بررسی: وضعیت کانتینرها، health پورت‌های ۳۰۰۳ و ۱۵۰۰۰ و منبع رمز ادمین.

گزینه‌های مفید:

```bash
bash voipiran/install/install-issabel.sh --help
bash voipiran/install/install-issabel.sh --prepare-only      # فقط آماده‌سازی، بدون build/start
bash voipiran/install/install-issabel.sh --skip-docker       # Docker از قبل نصب است
bash voipiran/install/install-issabel.sh --pipeline deepgram # تغییر pipeline پیش‌فرض
# فعال‌سازی اختیاری مدل محلی/بات/CLI (پیش‌فرض خاموش است):
bash voipiran/install/install-issabel.sh --local-ai --pipeline local_hybrid
bash voipiran/install/install-issabel.sh --bot
```

نکته‌ها:
- ورود به Admin UI با کاربر `admin` و **همان رمز ادمین پنل Connect (پورت ۹۰۰۰)**
  انجام می‌شود. اگر بعداً رمز ادمین پنل اصلی را عوض کردید، برای همگام‌سازی دوباره
  اجرا کنید:
  `sudo bash /opt/voipiran-ava/voipiran/install/sync-admin-password.sh`
- اگر پنل Connect روی سرور پیدا نشود، نصب با هشدار ادامه می‌دهد و AVA مثل قبل
  رمز یک‌بارمصرف در `config/.first-run-password` می‌سازد.
- پورت ۳۰۰۳ را از طریق فایروال/VPN/پروکسی محدود کنید یا با تانل SSH وصل شوید:
  `ssh -L 3003:127.0.0.1:3003 root@SERVER`.
- روی سرور ایران اگر `proxy.golang.org` بلاک باشد، پچ `0002` build مربوط به
  افزونه‌های Docker در `admin_ui` را با باینری‌های رسمی آماده انجام می‌دهد.

## به‌روزرسانی از upstream

روی سیستم توسعه (همین ریپو، شاخهٔ `voipiran`):

```bash
bash voipiran/scripts/sync-upstream.sh            # fetch + merge upstream/main
bash voipiran/scripts/sync-upstream.sh --push     # merge و push به origin
```

روی سرور بعد از push شدن شاخه:

```bash
cd /opt/voipiran-ava
sudo bash voipiran/scripts/update-server.sh --yes
```

## افزودن تغییرات وب/کد

- **فایل کامل جایگزین** (تغییر کامپوننت، ترجمه، برندینگ، ...):
  فایل را با همان مسیر نسبی داخل `voipiran/overlay/` بگذارید. مثال:
  `voipiran/overlay/admin_ui/frontend/src/components/layout/AppShell.tsx`
- **پچ کوچک** روی فایل upstream: دیف را در `voipiran/patches/0001-xxx.patch`
  ذخیره کنید (روی checkout تمیز با `git apply --check` تست شود).
- **تنظیمات سایت** (رمزها، API key، تنظیمات عملیاتی): فقط در `.env` و
  `config/ai-agent.local.yaml` روی سرور؛ هیچ‌وقت داخل overlay/patches/گیت نگذارید.

جزئیات کامل و قواعد برای ایجنت‌ها: [`AGENTS.md`](AGENTS.md)

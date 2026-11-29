<p align="center"><a href="README.md">English</a> · <b>فارسی</b></p>

<div dir="rtl">

# نود ربکا روی Railway

**فقط یک نود ربکا**، آمادهٔ دیپلوی روی Railway: [rebecca-node](https://github.com/rebeccapanel/rebecca-node) و Xray‌ی که اجرا می‌کند، روی Alpine Linux. نه پنل دارد و نه تونل BackPack. [پنل ربکای](https://github.com/rebeccapanel/Rebecca) خودت (مثلاً روی سرور ایران) از راه TCP Proxy ریلوی مستقیم به نود وصل می‌شود.

> این برنچ (`claude/rebecca-node`) برای دیپلوی جداگانه است. **آن را در `main` مرج نکن**، چون پروژهٔ BackPack و 3x-ui را پاک می‌کند.

</div>

```text
Rebecca panel ──▶ Railway TCP Proxy (xxxx.proxy.rlwy.net:11105) ──▶ rebecca-node :62050 ──▶ Xray
```

<div dir="rtl">

## راه‌اندازی

یک پنل ربکای در حال کار لازم داری. **پنل به نود وصل می‌شود**، نه برعکس.

**۱. در پنل نود بساز.** **نود‌ها ← افزودن نود** و یک نام بده. آدرس و پورت کنترل را در قدم ۴ می‌گیری، پس فعلاً هر مقداری بگذار (مثلاً `127.0.0.1` و `62050`). بعد از ذخیره، کل **بستهٔ نصب نود** را کپی کن: یک گواهی و یک کلید خصوصی، از اولین خط `-----BEGIN` تا آخرین خط `-----END`.

**۲. در Railway** از این مخزن (یا Fork خودت) دیپلوی کن و در **Settings ← Source** سرویس، برنچ `claude/rebecca-node` را انتخاب کن.

**۳. یک متغیر بساز** (**Variables ← New Variable**): نام `REBECCA_NODE_BUNDLE` و مقدار آن کل بسته. چندخطی بودن مشکلی ندارد؛ اگر خط‌ها هنگام چسباندن به هم هم بچسبند، خوانده می‌شود.

**۴. پورت نود را باز کن.** **Settings ← Networking ← TCP Proxy**، پورت `62050` را بنویس و دوباره دیپلوی کن. بعد در لاگ این‌ها را می‌بینی:

</div>

```text
[rebecca-node] install bundle taken from REBECCA_NODE_BUNDLE
[rebecca-node] starting rebecca-node 1.8.0 on port 62050
[rebecca-node] In your Rebecca panel give this node the address xxxx.proxy.rlwy.net and the control port 11105.
```

<div dir="rtl">

**۵. در پنل**، **آدرس** و **پورت کنترل** نود را همین مقدارها بگذار (پورتی که Railway داده، نه `62050`) و «اتصال مجدد» را بزن. وضعیت نود باید **متصل** شود.

**۶. راه کاربرها را باز کن.** قدم‌های بالا فقط پنل را وصل می‌کنند. کاربرها هم باید از بیرون به یک inbound برسند:

- در پنل یک inbound با ترنسپورت **WebSocket** و بدون TLS بساز که روی `0.0.0.0` و یک پورت آزاد مثل `2002` گوش بدهد (نه `62050` و `62051`).
- در Railway: **Settings ← Networking ← Generate Domain** با Target Port برابر `2002`.
- در **هاست** آن inbound: آدرس = دامنهٔ Railway، پورت `443`، امنیت **TLS**، و SNI و Host = همان دامنه.

inboundها بخشی از تنظیمات هستهٔ پنل‌اند و هر نودی که از همان تنظیمات استفاده کند آن‌ها را اجرا می‌کند.

**اختیاری: Volume.** یک Volume ریلوی با Mount Path برابر `/var/lib/rebecca-node` وصل کن. آن‌وقت نود آخرین تنظیمات را بعد از دیپلوی هم نگه می‌دارد و وقتی پنل در دسترس نیست Xray را اجرا می‌کند. بدون آن، نود منتظر می‌ماند تا پنل تنظیمات را دوباره بفرستد.

## متغیرها

| متغیر | لازم | توضیح |
|---|---|---|
| `REBECCA_NODE_BUNDLE` | بله (با Volume: دست‌کم بار اول) | **بستهٔ نصب نود** که پنل برای این نود می‌دهد، کامل. **محرمانه است.** اگر در پنل گواهی تازه ساختی، متغیر را عوض کن و دوباره دیپلوی کن |

متغیرهای پروژهٔ BackPack (`TUNNEL_LINK`، `XRAY_PANEL`، `PANEL_PATH`، `PANEL_PASSWORD` و `REBECCA_NODE_PUBLIC`) اینجا نادیده گرفته می‌شوند و می‌توانی پاکشان کنی.

## عیب‌یابی

| نشانه | علت و راه حل |
|---|---|
| `NOT STARTED: REBECCA_NODE_BUNDLE is not set` | متغیر را بساز و دوباره دیپلوی کن |
| `NOT STARTED: REBECCA_NODE_BUNDLE cannot be used` | متن ناقص است. هر دو بخش `CERTIFICATE` و `PRIVATE KEY` را کامل، از خط `-----BEGIN` تا خط `-----END`، بچسبان |
| `Make port 62050 reachable from the panel` | TCP Proxy ساخته نشده، یا بعد از ساختنش دیپلوی نشده |
| `the Railway TCP Proxy points at port …` | پورت TCP Proxy را `62050` کن |
| پنل: connection timeout | آدرس و پورت کنترل نود همان‌هایی است که لاگ گفته؟ روی سرور پنل بزن: `timeout 5 bash -c '</dev/tcp/ADDRESS/PORT' && echo open \|\| echo closed`. اگر سرویس روشن است و `closed` می‌گوید، احتمالاً مسیر آن سرور به Railway بسته است |
| پنل: خطای TLS یا گواهی | متغیر بستهٔ نود دیگری یا بستهٔ قدیمی را دارد |
| در لاگ حرف از BackPack یا تونل است | Railway برنچ دیگری را دیپلوی می‌کند: در **Settings ← Source** برنچ `claude/rebecca-node` را انتخاب کن |

## نکته‌ها

- پورت `62050` از اینترنت دیده می‌شود، ولی نود فقط کسی را می‌پذیرد که گواهی و کلید همین نود را دارد (mutual TLS). API خود Xray فقط روی `127.0.0.1` است.
- پنل مصرف کاربرها را هر چند ثانیه از نود می‌خواند. **اگر نود ری‌استارت یا دوباره دیپلوی شود، مصرفی که پنل هنوز نخوانده ثبت نمی‌شود** (rebecca-node آن را موقع خاموش شدن ذخیره نمی‌کند). اگر فقط پنل قطع باشد، بعداً ثبت می‌شود.
- دکمه‌های **ریبوت، ری‌استارت سرویس و آپدیت سرویسِ** نود را در پنل نزن؛ برای سرور معمولی‌اند. برای آپدیت، ورژن‌ها را در `Dockerfile` و چک‌سام‌ها را در `rebecca.sha256` عوض کن.
- **انتظار نمی‌رود** محدودیت سرعت و آی‌پی کاربران یا پروتکل‌های غیر Xray (OpenVPN، WireGuard و …) در این کانتینر کار کنند.
- ورژن‌ها ثابت‌اند: rebecca-node `v1.8.0` و Xray `v26.5.9` (تست‌شده با پنل `v1.9.5`).
- Fly.io در این برنچ تنظیم نشده.

## لایسنس

این مخزن این برنامه‌ها را بازتوزیع نمی‌کند؛ هنگام build از منبع رسمی‌شان گرفته می‌شوند. **rebecca-node** تحت AGPL-3.0 و **Xray-core** تحت MPL-2.0 است؛ **Alpine Linux**، Python و tini هم لایسنس خودشان را دارند.

</div>

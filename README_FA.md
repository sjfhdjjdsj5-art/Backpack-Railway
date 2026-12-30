# DNS Tunnels

<div dir="rtl">

SlipGate و MasterDnsVPN در یک اپ Fly.io، پشت یک روتر DNS روی پورت UDP 53.

## چه چیزهایی لازم است

- سازمان Fly.io با **پلن پولی**. تونل DNS به IPv4 اختصاصی نیاز دارد (هزینهٔ ماهانه) و پلن رایگان آن را نمی‌دهد.
- دامنه‌ای که بتوانید رکوردهای DNS آن را ویرایش کنید.
- توکن API فلای.

روی Railway کار نمی‌کند، چون UDP عمومی ندارد.

## استقرار از گیت‌هاب

۱. در Settings → Secrets and variables → Actions یک سکرت به نام `FLY_API_TOKEN` بسازید.

۲. در تب Actions گزینهٔ **Deploy to Fly.io** و بعد Run workflow را بزنید. بار اول `app_name` و `domain` را بدهید.

۳. لاگ اپ را باز کنید. رکوردهای DNS که باید بسازید (`A` و `NS`) آنجا نوشته شده.

## تنظیمات کلاینت

هر دو در لاگ چاپ می‌شوند (رمز دارند، برای کسی نفرستید). برای دیدن دوباره:

</div>

    fly ssh console -a my-app -C slipgate-links
    fly ssh console -a my-app -C masterdns-info

<div dir="rtl">

- **SlipGate:** لینک‌های `slipnet://` را وارد کلاینت کنید.
- **MasterDnsVPN:** خروجی `masterdns-info` را با نام `client_config.toml` ذخیره کنید و لیست resolverها را در `client_resolvers.txt` کنارش بگذارید. پروکسی SOCKS روی `127.0.0.1:18000` باز می‌شود.

## متغیرها

| نام | پیش‌فرض | توضیح |
|---|---|---|
| `SLIPGATE_DOMAIN` | اجباری | دامنهٔ شما |
| `SLIPGATE_USER` | `user1` | نام کاربر |
| `SLIPGATE_PASSWORD` | خودکار | ۸ تا ۶۴ کاراکتر |
| `SLIPGATE_DISABLE` | هیچ | تونل‌های خاموش، مثل `soar,naive` |
| `SLIPGATE_NAIVE_DOMAIN` | همان دامنه | دامنهٔ NaiveProxy |
| `MASTERDNS` | `yes` | با `no` خاموش می‌شود |
| `MASTERDNS_DOMAIN` | `m.<domain>` | زیردامنهٔ MasterDnsVPN |
| `MASTERDNS_ENCRYPTION` | `2` | ‏2 = ChaCha20؛ 3 و 4 و 5 = AES-GCM |
| `MASTERDNS_CONFIG` | هیچ | تنظیمات سرور (پایین) |
| `SLIPGATE_DNS_MTU` | `512` | بزرگ‌ترین جواب dnstt و vaydns ‏(512 تا 1232) |
| `MASTERDNS_DOWNLOAD_MTU` | `220` | اندازهٔ دانلود MasterDnsVPN، در فایل کلاینت نوشته می‌شود (100 تا 4000) |

در `MASTERDNS_CONFIG` کل فایل `server_config.toml` خودتان را بچسبانید، یا فقط خط‌هایی که می‌خواهید عوض شوند، مثلاً `LOG_LEVEL = "DEBUG"`. آن را به صورت **Variable** در Actions اضافه کنید و دوباره Deploy بزنید. برای برگشت به پیش‌فرض مقدارش را `none` بگذارید. دامنه، آدرس گوش‌دادن، فایل کلید و روش رمزنگاری همان مقدار پروژه می‌مانند و نام ناشناخته با هشدار نادیده گرفته می‌شود. مقدار اشتباه ممکن است مانع بالا آمدن اپ شود؛ دلیلش در لاگ است.

کاربران تونل به خود سرور و شبکه‌های خصوصی دسترسی ندارند.

## چه چیزی تست شده

در کانتینر محلی: MasterDnsVPN و dnstt ترافیک رد کردند، آدرس‌های خصوصی مسدود بودند و کلیدها بعد از ری‌استارت ماندند. روی اپ واقعی Fly (اتصال مستقیم با IP) جواب‌های بزرگ DNS اغلب در مسیر برگشت گم می‌شدند؛ با اندازه‌های کوچک پیش‌فرض بالا، ۱۲ انتقال از ۱۲ با MasterDnsVPN و dnstt پاس شد (فایل کوچک؛ سرعت اندازه‌گیری نشد؛ بقیهٔ روش‌ها از جمله slipstream تست نشدند). **هنوز تست نشده:** دامنهٔ واقعی، شبکهٔ داخل ایران و بقیهٔ روش‌های SlipGate در این ایمیج.

## فایل‌ها

| مسیر | چیست |
|---|---|
| `app/` | شروع کانتینر و فایروال |
| `slipgate/` | دستور `slipgate-links` |
| `masterdns/` | راه‌اندازی MasterDnsVPN و `masterdns-info` |
| `deploy/` | اسکریپت استقرار روی Fly |
| `Dockerfile` و `fly.toml` | ایمیج و تنظیمات Fly |

</div>

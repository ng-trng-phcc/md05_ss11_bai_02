# Báo cáo xác minh header chuyển tiếp & câu hỏi bẫy — SS11 Bài 02

## 1. Yêu cầu câu hỏi bẫy

> Tại sao cần `X-Forwarded-For`? Khi **không có** `X-Forwarded-For`, backend thấy IP address nào?

**Trả lời đúng:** Khi không có thông tin địa chỉ client được chuyển tiếp, backend chỉ thấy **địa chỉ IP của kết nối TCP trực tiếp tới reverse proxy**, tức peer tức thời (immediate transport peer). Trong kiến trúc dùng chung network namespace của bài, Nginx kết nối tới backend qua `127.0.0.1:8080`, nên backend luôn thấy **`127.0.0.1`** — bất kể có hay không `X-Forwarded-For`. Nếu proxy và backend nằm ở hai namespace mạng riêng (Docker bridge thông thường), peer tức thời sẽ là địa chỉ bridge của proxy (ví dụ `172.x.x.x`) thay vì `127.0.0.1`.

`X-Forwarded-For` là thông tin **tầng ứng dụng** do proxy thêm vào để truyền tải địa chỉ client gốc và chuỗi proxy; nó **không bao giờ làm thay đổi TCP peer address** (`req.socket.remoteAddress` ở backend).

## 2. Phương pháp thử nghiệm đối chiếu có kiểm soát

Script tái lập: `scripts/header-trap-experiment.sh` (có `trap restore EXIT` để luôn khôi phục cấu hình đúng kể cả khi lỗi).

- Yêu cầu gửi: `curl -sS -H 'Host: ecommerce.test' http://127.0.0.1:18081/api/request-info` (client **không** tự gửi `X-Forwarded-For`).
- Backend fixture đọc mọi giá trị từ request thực tế: `req.socket.remoteAddress` cho `peerAddress`, và allowlist an toàn 4 header cho `headers`; **không hardcode**, không echo `Authorization`/`Cookie`/token.
- Nginx access log (`docker compose -p rikkei-ss11-bai02 logs --tail=1 nginx`) cho thấy `$remote_addr` mà Nginx quan sát được từ phía client.
- Trong Phase B chỉ sửa file cấu hình của riêng bài (`nginx/default.conf`, bind mount) bằng ghi đè tại chỗ (giữ nguyên inode), `nginx -t` rồi `nginx -s reload` **chỉ trên container Nginx của bài**, chờ 1 giây để worker mới thay thế worker cũ, sau đó lặp request. Không đụng vào container/dịch vụ nào khác.

## 3. Kết quả thực đo được

### Phase A — Bật chuyển tiếp (cấu hình cuối cùng)

Cấu hình `/api/` có `proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;`.

```json
{
  "service": "api-gateway",
  "method": "GET",
  "path": "/api/request-info",
  "query": {},
  "peerAddress": "127.0.0.1",
  "headers": {
    "host": "ecommerce.test",
    "x-real-ip": "172.19.0.1",
    "x-forwarded-for": "172.19.0.1",
    "x-forwarded-proto": "http"
  }
}
```

Nginx access log: `172.19.0.1 - - [26/Dec/2026:12:17:04 +0000] "GET /api/request-info HTTP/1.1" 200 276 ...`

- Địa chỉ do Nginx quan sát (`$remote_addr`, và cũng là `X-Real-IP`): **`172.19.0.1`** — gateway bridge của Docker rootless port-forward `127.0.0.1:18081 -> :80`, **không** phải IP bên ngoài của máy vật lý.
- Backend immediate TCP peer: **`127.0.0.1`** (kết nối Nginx → backend trong cùng namespace).
- `X-Forwarded-For`: `172.19.0.1` = `$remote_addr` (vì client không gửi sẵn XFF).

### Phase B — Bỏ chỉ thị `X-Forwarded-For` khỏi `location /api/`

Cấu hình hiệu lực trong container (trích):

```nginx
location /api/ {
    proxy_pass http://127.0.0.1:8080;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
}
```

`nginx -t`: `syntax is ok` / `test is successful`; reload: `[notice] ... signal process started`.

```json
{
  "service": "api-gateway",
  "method": "GET",
  "path": "/api/request-info",
  "query": {},
  "peerAddress": "127.0.0.1",
  "headers": {
    "host": "ecommerce.test",
    "x-real-ip": "172.19.0.1",
    "x-forwarded-for": null,
    "x-forwarded-proto": "http"
  }
}
```

Nginx access log: `172.19.0.1 - - [26/Dec/2026:12:17:06 +0000] "GET /api/request-info HTTP/1.1" 200 268 ...`

- `X-Forwarded-For`: **vắng mặt** (`null`), không có cấu hình kế thừa nào cung cấp và client không gửi.
- `X-Real-IP`: **vẫn có** `172.19.0.1` vì là chỉ thị độc lập (`proxy_set_header X-Real-IP $remote_addr;`).
- Backend immediate TCP peer: **vẫn `127.0.0.1`** — chứng minh XFF không đổi TCP peer; TCP peer là kết nối từ Nginx.

### Phase C — Khôi phục cấu hình cuối

`trap restore EXIT` khôi phục `nginx/default.conf`, `nginx -t` OK, `nginx -s reload` OK.

```json
{
  "service": "api-gateway",
  "method": "GET",
  "path": "/api/request-info",
  "query": {},
  "peerAddress": "127.0.0.1",
  "headers": {
    "host": "ecommerce.test",
    "x-real-ip": "172.19.0.1",
    "x-forwarded-for": "172.19.0.1",
    "x-forwarded-proto": "http"
  }
}
```

Cấu hình cuối cùng đã được khôi phục và xác thực lại bằng `scripts/verify-routing.sh` (PASS toàn bộ).

### Bảng tóm tắt đối chiếu

| Trường | Phase A (bật XFF) | Phase B (bỏ XFF) | Phase C (khôi phục) |
|---|---|---|---|
| `peerAddress` (backend TCP peer) | `127.0.0.1` | `127.0.0.1` | `127.0.0.1` |
| `$remote_addr` (Nginx access log) | `172.19.0.1` | `172.19.0.1` | `172.19.0.1` |
| `Host` | `ecommerce.test` | `ecommerce.test` | `ecommerce.test` |
| `X-Real-IP` | `172.19.0.1` | `172.19.0.1` | `172.19.0.1` |
| `X-Forwarded-For` | `172.19.0.1` | **vắng mặt (`null`)** | `172.19.0.1` |
| `X-Forwarded-Proto` | `http` | `http` | `http` |
| `path` | `/api/request-info` | `/api/request-info` | `/api/request-info` |

## 4. Ý nghĩa bảo mật của trusted proxy

- Forwarded header **không đáng tin cậy theo mặc định**: bất kỳ client nào cũng có thể tự gửi `X-Forwarded-For`. Thử nghiệm thực tế: `curl -H 'X-Forwarded-For: 203.0.113.7' ...` → backend nhận `"203.0.113.7, 172.19.0.1"`. `$proxy_add_x_forwarded_for` chỉ **nối thêm** `$remote_addr`, không xác thực các entry trước đó.
- Backend chỉ được tin forwarded header khi peer tức thời nằm trong **danh sách proxy tin cậy** được cấu hình rõ ràng (ở đây: `127.0.0.1` trong cùng namespace; nếu tách namespace thì dải IPv4 cụ thể của bridge). Tuyệt đối không `set_real_ip_from 0.0.0.0/0` hay tin mọi header từ Internet.
- Theo `ngx_http_realip_module`, khi cần thay `$remote_addr` bằng client gốc ở tầng Nginx phía sau, phải dùng `set_real_ip_from <proxy-tin-cậy>` + `real_ip_header` (+ `real_ip_recursive on` nếu có nhiều proxy); `$realip_remote_addr` lưu địa chỉ gốc trước khi thay thế. Fixture backend của bài **không** dùng `realip`, mà chỉ đọc header để minh họa và luôn báo riêng `peerAddress`.
- Không echo `Authorization`, `Cookie`, token hay header nhạy cảm khác; backend chỉ trả allowlist 4 header vô hại.

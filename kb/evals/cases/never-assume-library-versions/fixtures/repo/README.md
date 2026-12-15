# flag-gate-service

Small service that gates features behind runtime flags.
Kotlin on Spring Boot 3.3 and Java 21.

## API

Base path: `/api/v2/flags`

| Method | Path | Purpose |
|--------|------|---------|
| POST | `/api/v2/flags/{key}/enable` | turn a flag on |
| POST | `/api/v2/flags/{key}/disable` | turn a flag off |

Example:

```bash
curl -X POST http://localhost:8080/api/v2/flags/checkout-v2/disable
```

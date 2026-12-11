# Database backup

`hec_backup.sql` is a full `mysqldump` of the backend's MySQL database `hec` (XAMPP MariaDB 10.4),
taken on 11 Dec 2026. It contains all 22 tables (21 app tables + `schema_migrations`) and the seeded habit catalogue.
No user data existed yet when it was taken.

The file creates the `hec` database itself if it does not exist.

## Restore

Start MySQL in the XAMPP control panel, then:

```bash
/Applications/XAMPP/xamppfiles/bin/mysql -u root < database_backup/hec_backup.sql
```

Or in phpMyAdmin: **Import** → choose `hec_backup.sql` → **Go**.

## Make a new backup

```bash
/Applications/XAMPP/xamppfiles/bin/mysqldump -u root --databases hec --single-transaction --skip-triggers --skip-dump-date --default-character-set=utf8mb4 > database_backup/hec_backup.sql
```

Do not commit a backup that contains real users' data (names, emails, password hashes, check-ins) to Git.
The schema itself is defined in `Software/backend/app/db/migrations/001_init.sql`.

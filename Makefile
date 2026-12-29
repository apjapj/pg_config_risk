EXTENSION = pg_config_risk
DATA      = pg_config_risk--0.1.0.sql pg_config_risk--0.2.0.sql pg_config_risk--0.1.0--0.2.0.sql
PGFILEDESC = "pg_config_risk - which setting is putting my data at risk"

PG_CONFIG = pg_config
PGXS := $(shell $(PG_CONFIG) --pgxs)
include $(PGXS)

TESTDB ?= postgres
PG ?= 18

prove:
	pg_prove --dbname $(TESTDB) test/*.sql

lint:
	./scripts/lint.sh

check-contract:
	./scripts/check-contract.sh

defects:
	./scripts/check-defects.sh $(PG)

bench-overhead:
	./scripts/bench-overhead.sh --force $(if $(N),--repeat=$(N),)

check-uninstall:
	./scripts/check-uninstall.sh --local

check-upgrade:
	./scripts/check-upgrade.sh --local

.PHONY: prove lint check-contract defects bench-overhead check-uninstall check-upgrade

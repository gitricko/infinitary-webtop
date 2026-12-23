DOCKER_NAME=infinitary-webtop
DOCKER_IMAGE_NAME=infinitary-webtop
VOLUME_NAME=infinitary-webtop-config
BACKUP_FILE=infinitary_config_backup.tar.gz
BACKUP_DIR=./backup

.PHONY: start start-codespace start-codespace-test-image stop dev docker-build colima-start colima-stop colima-delete update-image backup restore check-deps check-deps-fix seed-infinitary clean

colima-start:
	colima start --profile infinitary-webtop --cpu 6 --memory 8 --disk 100

colima-stop:
	colima stop --profile infinitary-webtop

colima-delete:
	colima delete -f --data --profile infinitary-webtop

start:
	PUID=$(shell id -u) \
	PGID=$(shell id -g) \
	docker compose up -d
	if [ -z "$$NO_LOGS" ]; then \
		docker compose logs -f; \
	fi

start-codespace:
	PUID=$(shell id -u) \
	PGID=$(shell id -g) \
	docker compose \
		-f docker-compose.yml \
		-f docker-compose.local.yml \
		up -d
	if [ -z "$$NO_LOGS" ]; then \
		docker compose \
			-f docker-compose.yml \
			-f docker-compose.local.yml \
			logs -f; \
	fi

start-codespace-test-image:
	$(MAKE) start-codespace DOCKER_URI=ghcr.io/gitricko/infinitary-webtop:test

stop:
	docker compose down

dev:
	$(MAKE) stop
	$(MAKE) docker-build
	DOCKER_URI=$(DOCKER_IMAGE_NAME):latest $(MAKE) start

update-image:
	$(MAKE) stop
	-docker rm -f $(DOCKER_NAME)
	-docker rmi $(DOCKER_IMAGE_NAME) ghcr.io/gitricko/$(DOCKER_IMAGE_NAME)
	$(MAKE) start

backup:
	mkdir -p $(BACKUP_DIR)
	@echo "Backing up volume: $(VOLUME_NAME) to $(BACKUP_DIR)/$(BACKUP_FILE)"
	docker compose down
	@mkdir -p $(BACKUP_DIR)
	docker run --rm \
	  -v $(VOLUME_NAME):/volume \
	  -v $(shell pwd)/$(BACKUP_DIR):/backup \
	  alpine \
	  tar czf /backup/$(BACKUP_FILE) -C /volume .
	@echo "Backup complete! Size of file: $$(du -h backup/$(BACKUP_FILE) | awk '{print $$1}')"
	docker compose up -d

restore:
	@test -f "$(BACKUP_DIR)/$(BACKUP_FILE)" || (echo "Error: $(BACKUP_DIR)/$(BACKUP_FILE) does not exist" && exit 1)
	@echo "Restoring volume: $(VOLUME_NAME) from $(BACKUP_DIR)/$(BACKUP_FILE)"
	docker compose down
	docker run --rm \
	  -v $(VOLUME_NAME):/volume \
	  -v $(shell pwd)/$(BACKUP_DIR):/backup \
	  alpine \
	  sh -c "cd /volume && rm -rf * && tar xzf /backup/$(BACKUP_FILE)"
	@echo "Restore complete!"
	docker compose up -d

docker-build:
	docker build -t $(DOCKER_IMAGE_NAME) -f ./docker/Dockerfile ./docker

check-deps:
	./scripts/check-deps.sh

check-deps-fix:
	./scripts/check-deps.sh --fix

# Preset Infinitary's headless configuration before/without its first windowed
# run: the account store (the OmniRoute custom connection, as data files under
# <userData>/accounts/) plus the DB rows that point the first mate at it.
# The image copies docker/infinitary-seed to /opt/infinitary-seed at build
# time, but docker/start-infinitary.sh applies it on FIRST BOOT (never at
# build time - a named volume shadows build-time writes under /config), so a
# fresh container is configured with no UI pass; re-running it here is
# idempotent and never overwrites a file a container already has.
# See scripts/seed-infinitary-settings.sh --help for the why and for the four
# places Infinitary keeps its settings. Run as the user that owns the data
# folder; pass --no-accounts to seed only the account store (no DB rows) or
# --only-rows to seed only the DB rows.
seed-infinitary:
	./scripts/seed-infinitary-settings.sh

clean:
	$(MAKE) stop
	-docker rm -f $(DOCKER_NAME)
	-docker rmi $(DOCKER_IMAGE_NAME)
	-docker volume rm -f $(VOLUME_NAME)

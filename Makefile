DOCKER_NAME=infinitary-webtop
DOCKER_IMAGE_NAME=infinitary-webtop
VOLUME_NAME=infinitary-webtop-config

.PHONY: docker-build start start-codespace stop dev colima-start colima-stop clean

colima-start:
	colima start --profile infinitary-webtop --cpu 6 --memory 8 --disk 100

colima-stop:
	colima stop --profile infinitary-webtop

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

stop:
	docker compose down

dev:
	$(MAKE) stop
	$(MAKE) docker-build
	DOCKER_URI=$(DOCKER_IMAGE_NAME):latest $(MAKE) start

docker-build:
	docker build -t $(DOCKER_IMAGE_NAME) -f ./docker/Dockerfile ./docker

clean:
	$(MAKE) stop
	-docker rm -f $(DOCKER_NAME)
	-docker rmi $(DOCKER_IMAGE_NAME)
	-docker volume rm -f $(VOLUME_NAME)

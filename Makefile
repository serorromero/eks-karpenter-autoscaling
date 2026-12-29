.PHONY: validate fmt test manifests

validate: fmt test manifests

fmt:
	terraform fmt -check -recursive

test:
	terraform init -backend=false
	terraform validate
	terraform test

manifests:
	python3 tests/validate_manifests.py

region := us-central1
version := 8.19.26
image_registry :=

define inject_image
	@if [ -n "$(image_registry)" ]; then \
		awk -v ver="$(version)" -v img="$(image_registry)/$(2):$(version)" \
			'{ print; if ($$0 == "  version: " ver) print "  image: " img }' "$(1)" > "$(1).tmp" \
			&& mv "$(1).tmp" "$(1)"; \
	fi
endef

init:
	@[ -d deploy ] || mkdir -p deploy
	@[ -f deploy/cert.yml ] || cp -a templates/cert.yml deploy/
	@[ -f deploy/lb.yml ] || cp -a templates/lb.yml deploy/
	@[ -f deploy/snapshotter.yml ] || cp -a templates/snapshotter.yml deploy/
	@sed 's/version: 8\.19\.26/version: $(version)/g' templates/kbn.yml > deploy/kbn.yml
	@sed 's/version: 8\.19\.26/version: $(version)/g' templates/apm.yml > deploy/apm.yml
	$(call inject_image,deploy/kbn.yml,kibana)
	$(call inject_image,deploy/apm.yml,apm-server)

init_single: init
	@sed 's/version: 8\.19\.26/version: $(version)/g' templates/es.single_node.yml > deploy/es.yml
	$(call inject_image,deploy/es.yml,elasticsearch)

init_allrole: init
	@sed -e 's/us-central1/$(region)/g' -e 's/version: 8\.19\.26/version: $(version)/g' templates/es.all_role.yml > deploy/es.yml
	@grep -q "$(region)-a" deploy/es.yml || { echo "ERROR: region substitution failed"; exit 1; }
	$(call inject_image,deploy/es.yml,elasticsearch)

init_prod: init
	@sed -e 's/us-central1/$(region)/g' -e 's/version: 8\.19\.26/version: $(version)/g' templates/es.prod.yml > deploy/es.yml
	@grep -q "$(region)-a" deploy/es.yml || { echo "ERROR: region substitution failed"; exit 1; }
	$(call inject_image,deploy/es.yml,elasticsearch)

.PHONY: init init_single init_allrole init_prod

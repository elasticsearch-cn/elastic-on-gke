region := us-central1
version := 8.19.26
image_registry :=

init:
	@[ -d deploy ] || mkdir -p deploy
	@[ -f deploy/cert.yml ] || cp -a templates/cert.yml deploy/
	@[ -f deploy/lb.yml ] || cp -a templates/lb.yml deploy/
	@[ -f deploy/snapshotter.yml ] || cp -a templates/snapshotter.yml deploy/
	@sed 's/version: 8\.19\.26/version: $(version)/g' templates/kbn.yml > deploy/kbn.yml
	@sed 's/version: 8\.19\.26/version: $(version)/g' templates/apm.yml > deploy/apm.yml
	@if [ -n "$(image_registry)" ]; then \
		sed -i 's|^  version: $(version)$$|  version: $(version)\n  image: $(image_registry)/kibana:$(version)|' deploy/kbn.yml; \
		sed -i 's|^  version: $(version)$$|  version: $(version)\n  image: $(image_registry)/apm-server:$(version)|' deploy/apm.yml; \
	fi

init_single: init
	@sed 's/version: 8\.19\.26/version: $(version)/g' templates/es.single_node.yml > deploy/es.yml
	@if [ -n "$(image_registry)" ]; then \
		sed -i 's|^  version: $(version)$$|  version: $(version)\n  image: $(image_registry)/elasticsearch:$(version)|' deploy/es.yml; \
	fi

init_allrole: init
	@sed -e 's/us-central1/$(region)/g' -e 's/version: 8\.19\.26/version: $(version)/g' templates/es.all_role.yml > deploy/es.yml
	@grep -q "$(region)-a" deploy/es.yml || { echo "ERROR: region substitution failed"; exit 1; }
	@if [ -n "$(image_registry)" ]; then \
		sed -i 's|^  version: $(version)$$|  version: $(version)\n  image: $(image_registry)/elasticsearch:$(version)|' deploy/es.yml; \
	fi

init_prod: init
	@sed -e 's/us-central1/$(region)/g' -e 's/version: 8\.19\.26/version: $(version)/g' templates/es.prod.yml > deploy/es.yml
	@grep -q "$(region)-a" deploy/es.yml || { echo "ERROR: region substitution failed"; exit 1; }
	@if [ -n "$(image_registry)" ]; then \
		sed -i 's|^  version: $(version)$$|  version: $(version)\n  image: $(image_registry)/elasticsearch:$(version)|' deploy/es.yml; \
	fi

.PHONY: init init_single init_allrole init_prod

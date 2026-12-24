init:
	@terraform init

fmt:
	@terraform fmt -check -recursive

validate: init
	@terraform validate

plan:
	@terraform plan -out=elastic.tfplan

gke: init plan
	@terraform apply elastic.tfplan

clean:
	@terraform destroy
	@rm -f elastic.tfplan

.PHONY: init fmt validate plan gke clean

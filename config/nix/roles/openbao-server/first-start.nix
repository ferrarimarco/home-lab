# The self-initialization of the secrets store, which OpenBao runs once per
# storage. A plain function, so that scripts/run-openbao.sh evaluates it for the
# temporary instance without the flake.
{
  # The committed certificate of the operator's login
  operatorCertificateFile,
}:
let
  # The restore alone: a restored snapshot brings the policy that applies after
  # it
  operatorAdminPolicy = ''
    path "sys/storage/raft/snapshot" {
      capabilities = ["update"]
    }
  '';
in
{
  initialize = [
    {
      logins.request = [
        {
          enable-certificate-logins = {
            operation = "update";
            path = "sys/auth/cert";
            data.type = "cert";
          };
        }
        {
          policy-operator-admin = {
            operation = "update";
            path = "sys/policies/acl/operator-admin";
            data.policy = operatorAdminPolicy;
          };
        }
        {
          login-operator-admin = {
            operation = "update";
            path = "auth/cert/certs/operator-admin";
            data = {
              certificate = {
                eval_type = "string";
                eval_source = "file";
                path = operatorCertificateFile;
              };
              token_policies = [ "operator-admin" ];
            };
          };
        }
      ];
    }
  ];
}

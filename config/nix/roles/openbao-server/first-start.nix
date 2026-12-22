# The self-initialization of the secrets store, which OpenBao runs once per
# storage. A plain function, so that scripts/run-openbao.sh evaluates it for the
# temporary instance without the flake.
{
  # The committed certificate of the operator's login
  operatorCertificateFile,
  # The certificate that the server generated for its own login
  localCertificateFile,
}:
let
  declaration = import ./declaration.nix {
    inherit operatorCertificateFile localCertificateFile;
  };

  # The two logins without which nothing logs in: apply-declaration.sh, as the
  # second one, brings the rest of the declaration
  firstLogins = [
    "operator-admin"
    "server-local"
  ];

  requestsOf =
    name:
    let
      login = declaration.logins.${name};
    in
    [
      {
        "policy-${name}" = {
          operation = "update";
          path = "sys/policies/acl/${name}";
          data.policy = declaration.policies.${name};
        };
      }
      {
        "login-${name}" = {
          operation = "update";
          path = "auth/cert/certs/${name}";
          data = {
            certificate = {
              eval_type = "string";
              eval_source = "file";
              path = login.certificateFile;
            };
            token_policies = [ name ];
            token_ttl = login.tokenLifetime;
            token_max_ttl = login.tokenLifetime;
          };
        };
      }
    ];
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
      ]
      ++ builtins.concatMap requestsOf firstLogins;
    }
  ];
}

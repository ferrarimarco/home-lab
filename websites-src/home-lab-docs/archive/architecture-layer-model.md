# Architectural layer model

The former architecture overview described the lab as a stack of layers, each
with its scope. The model was recorded as an intent on 2026-10-19. The
[todo item](../architecture/README.md#documentation) asks whether to adopt it or
to discard it.

```text
+---------------------+
|      Workloads      |
|---------------------|
|       Platform      |
|---------------------|
|  System | External  |
|---------------------|
|      Bootstrap      |
|---------------------|
| Hardware management |
|---------------------|
|  Physical hardware  |
+---------------------+
```

- `Workloads`: user-facing applications.
- `Platform`: the essential components that run the workloads.
- `External`: external services.
- `System`: critical system components, such as the hypervisor.
- `Bootstrap`: automated configuration and deployment processes.
- `Hardware management`: physical hardware control, such as IPMI, Redfish, and
  KVM.
- `Physical hardware`: the hardware resources.

## Fit with the repository on 2026-10-19

The model separates the concerns the lab has, but nothing followed it: the
configuration tree is split by tool (Ansible, Nix, Terraform), the
specifications index was not grouped by layer, and the hardware management layer
had no component beyond the `ipmitool` package and the BMC power-on of the boot
role. Adopting it means grouping the specifications index and the todo
subsections by layer.

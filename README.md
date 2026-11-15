# 西门子AX开发平台测试

Development workflow (language server, `apax verify`, dependency management):
[docs/development-workflow.md](docs/development-workflow.md).

This repository is an Apax workspace: reusable libraries in `libs/`, the PLC
application in `apps/warehouse-line`, integration tests in `tests/`. **The
setup and hardware commands below (`apax install`, `apax run ...`, `hc/`,
`certificate/`) belong to the application: run them in `apps/warehouse-line`.**
How the libraries are installed and imported in the apps:
[docs/workspace.md](docs/workspace.md). Layout: [docs/project-notes.md](docs/project-notes.md); design:
[docs/architecture-plan.md](docs/architecture-plan.md).

## prequisiete


0. prepare
### apax
```
apax install
apax self-update

apax update --catalog
apax update


#Force a download and update of your SIMATIC AX license. Local license expires after 30 days.
apax update-license  --detailed-info

# on new plcsim
apax run load_hwcn_image_init

```

- https://github.com/simatic-ax/apax-cheat-sheet
- https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/system-serde/10.4.16/system.serialization-overview
- https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/diagnostic-buffer/2.1.1/diagnostic-buffer/automatic-connection-sharing



### plcsim

- install [Loopback Adapter](https://learn.microsoft.com/zh-cn/troubleshoot/windows-server/networking/install-microsoft-loopback-adapter) 
- set ip address of Loopback Adapter
- use Plcsimadv Single Adapter with Loopback

1. generate hardware template

```
apax hwc generate-template-file --order-number "6ES7 511-1AL03-0AB0" --version "V3.1" -o hc/templates --template-name hc-test
```

2. create hardware configuratoin: `./hc/Device_PLC_1.hwl.yml`
```
## This is a hardware configuration file for a device using a predefined PLC config on Slot 1.
## The referenced template 'MyPlc_Template' although should be created beforehand using the appropriate script with order-number and version.
Devices:
    - Name: 'Device_1'
      Modules:
        - Apply: 'hc-test'
          Arguments:
            NAME: 'PLC_1'
            IP_ADDRESS_X1: '192.168.10.20/24' # CIDR notation 192.168.10.20/24 → IP 192.168.0.1 with subnet mask 255.255.255.0

```
3. create certificate , run in `wsl`
[link](https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/hw-docs/4.4.0/security/authentication/how-to-create-a-certificate-via-openssl/generating-a-self-signed-pkcs12-certificate/generating-the-certificate-via-script)


```
./createCertificateViaOpenSSL.sh
```


4. onetime setup
on new project
```
apax run setup_hw_security
apax run import_certificate
apax run set_password
```
on new plcsim adv instance
```
apax run load_hwcn_image_init
apax run setpassword
```

5. build and upload
```
apax install
apax run play
```

6. set monitor `.vscode\launch.json`
```
{
    // This is the configuration file for local debugging. This is not needed in a remote environment and can be deleted
    // Use IntelliSense to learn about possible attributes.
    // Hover to view descriptions of existing attributes.
    // For more information, visit: https://go.microsoft.com/fwlink/?linkid=830387
    "version": "0.2.0",
    "configurations": [
    
        {
            "name": "Debug live on PLC",
            "type": "plc-debug",
            "request": "launch",
            "program": "${workspaceFolder}",
            "ip": "192.168.10.20",
            "username": "User1",
            "password": "xxxx",
            "certificate": "${workspaceFolder}/certificate/reference_x509.crt"
        }
    ]
}
```

## monitor
```
apax run monplc
```

## MQTT broker
[broker](https://www.coreflux.org/)


## program
### mqtt
change brokerIp
```
        brokerIp   : Siemens.Simatic.Communication.IPConfiguration.IPv4
                        := [byte#192, byte#168, byte#10, byte#11];  // <-- YOUR PC IP
```



```
python .\tools\generate_st_serde.py .\src\project\site_1\types.st -o .\src\types-generated.st
```

## communication
ConnectionId must be unique for tcp and mqtt
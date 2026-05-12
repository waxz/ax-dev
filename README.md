# 西门子AX开发平台测试

## prequisiete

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
```
apax run setup_hw_security
apax run import_certificate
apax run set_password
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
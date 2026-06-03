USING Siemens.Simatic.Communication.OUC;
USING Siemens.Simatic.Communication.OpenUser;
USING Siemens.Simatic.Communication.MQTT;
USING Siemens.Simatic.Communication.Util;
USING System.Strings;
USING System.Serialization;


/*
#### IO map

1. control box
button: start, stop,reset
led, auto,stop,warn
errormsg

2. belt
motor command: enable, speed
motor state: state, speed

3. sensor
IR
Banner

#### Controller Main Logic
1. running state transition
idle -> running -> suspend -> stop
running -> error -> reset -> running

2. belt layout configuration
graph
link table


2. sequence start



*/



TYPE

    Station_1_Input : STRUCT
        sensor_1 : BYTE;
        sensor_2 : BYTE;
        sensor_3 : BYTE;
        sc_1_speed : REAL;
        sc_1_direction : REAL;
    END_STRUCT;
END_TYPE

TYPE
    Station_1_Output : STRUCT
        sc_1_speed : REAL;
        sc_1_direction : REAL;
    END_STRUCT;
END_TYPE
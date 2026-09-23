// Reads only active Wi-Fi link metrics. No network scan, SSID or BSSID access.
#import <Foundation/Foundation.h>
#import <CoreWLAN/CoreWLAN.h>

int main(void) {
    @autoreleasepool {
        CWInterface *interface = [[CWWiFiClient sharedWiFiClient] interfaceWithName:@"en0"];
        if (!interface) { puts("{\"available\":false}"); return 1; }
        CWChannel *channel = interface.wlanChannel;
        NSDictionary *metrics = @{
            @"available": @YES,
            @"power_on": @(interface.powerOn),
            @"rssi_dbm": @(interface.rssiValue),
            @"noise_dbm": @(interface.noiseMeasurement),
            @"tx_rate_mbps": @(interface.transmitRate),
            @"channel_number": @(channel.channelNumber),
            @"channel_band_enum": @(channel.channelBand),
            @"channel_width_enum": @(channel.channelWidth)
        };
        NSData *data = [NSJSONSerialization dataWithJSONObject:metrics options:0 error:nil];
        if (!data) return 1;
        puts([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
    }
    return 0;
}

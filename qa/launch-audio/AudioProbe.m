#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>

@interface AudioProbe : UIResponder <UIApplicationDelegate>
@property (strong, nonatomic) UIWindow *window;
@property (strong, nonatomic) AVAudioPlayer *player;
@property (strong, nonatomic) NSTimer *timer;
@end

@implementation AudioProbe
- (void)write:(NSDictionary *)values name:(NSString *)name {
    NSURL *directory = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSData *data = [NSJSONSerialization dataWithJSONObject:values options:NSJSONWritingSortedKeys error:NULL];
    [data writeToURL:[directory URLByAppendingPathComponent:name] atomically:YES];
}
- (void)sample {
    if (self.player == nil) return;
    [self write:@{@"time": @(self.player.currentTime), @"playing": @(self.player.isPlaying),
                  @"at": @(NSDate.date.timeIntervalSince1970)} name:@"sample.json"];
}
- (void)interruption:(NSNotification *)notification {
    if ([notification.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] != AVAudioSessionInterruptionTypeBegan) return;
    [self write:@{@"began": @YES, @"at": @(NSDate.date.timeIntervalSince1970)} name:@"interruption.json"];
}
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    UIViewController *screen = [[UIViewController alloc] init];
    screen.view.backgroundColor = UIColor.systemBackgroundColor;
    UILabel *label = [[UILabel alloc] init];
    label.text = @"Offline background audio fixture";
    [label sizeToFit];
    label.center = CGPointMake(190, 190);
    [screen.view addSubview:label];
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = screen;
    [self.window makeKeyAndVisible];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(interruption:)
        name:AVAudioSessionInterruptionNotification object:nil];

    NSError *error = nil;
    NSURL *tone = [NSBundle.mainBundle URLForResource:@"tone" withExtension:@"wav"];
    AVAudioSession *session = AVAudioSession.sharedInstance;
    if (tone != nil && [session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:&error]
        && [session setActive:YES error:&error]) {
        self.player = [[AVAudioPlayer alloc] initWithContentsOfURL:tone error:&error];
        if ([self.player play]) {
            [self sample];
            __weak AudioProbe *weak = self;
            self.timer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) { [weak sample]; }];
            return YES;
        }
    }
    [self write:@{@"error": error.localizedDescription ?: @"No tone / audio player did not start"} name:@"error.json"];
    return YES;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(AudioProbe.class)); }
}

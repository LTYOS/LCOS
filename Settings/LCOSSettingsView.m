#import "LCOSSettingsView.h"
#import "LCOSLogManager.h"
#import "LCOSUpdateManager.h"
#import "LCOSDeveloperSettingsView.h"
#import "LCOSPersonalizationView.h"
#import "LCOSSigningView.h"
#import "LCOSLaunchBridge.h"
#import "LCOSCore.h"

@interface LCOSCore (LCOSSettingsInteraction)
- (void)updateInteractionState;
@end

@interface LCOSSettingsView ()
@property (nonatomic, strong) UISwitch *nativeInteractionSwitch;
@property (nonatomic, strong) UILabel *updateStatusLabel;
@property (nonatomic, assign) BOOL updateInProgress;
@end

@implementation LCOSSettingsView

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (instancetype)initWithNibName:(NSString *)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    return [self init];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"LCOS 设置";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    UIButton *closeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [closeButton setTitle:@"×" forState:UIControlStateNormal];
    [closeButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    closeButton.tintColor = UIColor.whiteColor;
    closeButton.titleLabel.font = [UIFont systemFontOfSize:24 weight:UIFontWeightLight];
    closeButton.backgroundColor = [UIColor colorWithWhite:0.35 alpha:0.85];
    if (@available(iOS 26.0, *)) {
        closeButton.preferredBehavioralStyle = UIBehavioralStylePad;
    }
    closeButton.layer.cornerRadius = 16;
    closeButton.layer.masksToBounds = YES;
    closeButton.translatesAutoresizingMaskIntoConstraints = NO;
    closeButton.accessibilityLabel = @"退出设置";
    [closeButton addTarget:self action:@selector(closeSettings) forControlEvents:UIControlEventTouchUpInside];
    [NSLayoutConstraint activateConstraints:@[
        [closeButton.widthAnchor constraintEqualToConstant:32],
        [closeButton.heightAnchor constraintEqualToConstant:32]
    ]];
    UIBarButtonItem *closeItem = [[UIBarButtonItem alloc] initWithCustomView:closeButton];
    if (@available(iOS 26.0, *)) closeItem.hidesSharedBackground = YES;
    self.navigationItem.rightBarButtonItem = closeItem;
    self.updateStatusLabel = [[UILabel alloc] init];
    self.updateStatusLabel.text = [NSString stringWithFormat:@"当前版本：%@", LCOSUpdateManager.shared.currentVersion];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Settings viewDidLoad"];
    self.tableView.tableFooterView = [self dataDirectoryFooterView];
}
- (UIView *)dataDirectoryFooterView {
    UIView *footer = [[UIView alloc] initWithFrame:CGRectZero];
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.font = [UIFont systemFontOfSize:11];
    label.textColor = UIColor.secondaryLabelColor;
    label.numberOfLines = 0;
    label.text = [[LCOSLogManager sharedManager] diagnosticDescription];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [footer addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor constant:16],
        [label.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor constant:-16],
        [label.topAnchor constraintEqualToAnchor:footer.topAnchor constant:12],
        [label.bottomAnchor constraintEqualToAnchor:footer.bottomAnchor constant:-12]
    ]];
    footer.frame = CGRectMake(0, 0, CGRectGetWidth(self.tableView.bounds), 1);
    return footer;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return section == 2 ? 3 : 1; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @[@"宿主交互", @"桌面", @"功能与维护"][section];
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) return @"关闭后停用 LiveContainer 原生导航、右缘手势和后台入口。\n\nDock 栏上滑进入 LCOS 不受影响。";
    if (section == 2) return self.updateStatusLabel.text;
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.textLabel.numberOfLines = 0;
    if (indexPath.section == 0) {
        cell.textLabel.text = @"LiveContainer 交互";
        cell.imageView.image = [UIImage systemImageNamed:@"sidebar.right"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
        self.nativeInteractionSwitch = [[UISwitch alloc] init];
        self.nativeInteractionSwitch.on = LCOSNativeInteractionEnabled();
        [self.nativeInteractionSwitch addTarget:self action:@selector(nativeInteractionChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = self.nativeInteractionSwitch;
    } else if (indexPath.section == 1) {
        cell.textLabel.text = @"个性化桌面";
        cell.imageView.image = [UIImage systemImageNamed:@"paintpalette"];
    } else if (indexPath.row == 0) {
        cell.textLabel.text = @"开发者功能";
        cell.imageView.image = [UIImage systemImageNamed:@"hammer"];
    } else if (indexPath.row == 1) {
        cell.textLabel.text = @"检查更新";
        cell.imageView.image = [UIImage systemImageNamed:@"arrow.triangle.2.circlepath"];
        cell.accessoryType = self.updateInProgress ? UITableViewCellAccessoryNone : UITableViewCellAccessoryDisclosureIndicator;
    } else {
        cell.textLabel.text = @"导出日志";
        cell.imageView.image = [UIImage systemImageNamed:@"square.and.arrow.up"];
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        [self.navigationController pushViewController:[[LCOSPersonalizationView alloc] init] animated:YES];
    } else if (indexPath.section == 2 && indexPath.row == 0) {
        [self.navigationController pushViewController:[[LCOSDeveloperSettingsView alloc] init] animated:YES];
    } else if (indexPath.section == 2 && indexPath.row == 1) {
        [self checkForUpdates];
    } else if (indexPath.section == 2) {
        [self exportLogs];
    }
}
- (void)exportLogs {
    NSError *error = nil;
    NSURL *directory = [[LCOSLogManager sharedManager] moveLogsToVisibleDirectory:&error];
    if (!directory) {
        [self presentAlert:@"日志导出失败" message:error.localizedDescription ?: @"未能移动日志，请查看路径诊断。"];
        return;
    }
    UIActivityViewController *activity = [[UIActivityViewController alloc] initWithActivityItems:@[directory] applicationActivities:nil];
    activity.popoverPresentationController.sourceView = self.tableView;
    activity.popoverPresentationController.sourceRect = [self.tableView rectForRowAtIndexPath:[NSIndexPath indexPathForRow:2 inSection:2]];
    [self presentViewController:activity animated:YES completion:nil];
}
- (void)closeSettings {
    [self.navigationController dismissViewControllerAnimated:YES completion:nil];
}
- (void)nativeInteractionChanged:(UISwitch *)sender {
    LCOSSetNativeInteractionEnabled(sender.isOn);
    [LCOSCore.sharedInstance updateInteractionState];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Settings: native interaction = %@", sender.isOn ? @"ON" : @"OFF"]];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *footer = self.tableView.tableFooterView;
    if (!footer) return;
    CGFloat width = CGRectGetWidth(self.tableView.bounds);
    if (width <= 0) return;
    CGFloat height = [footer systemLayoutSizeFittingSize:CGSizeMake(width, 0)
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height;
    if (height > 0 && fabs(CGRectGetHeight(footer.frame) - height) > 0.5) {
        footer.frame = CGRectMake(0, 0, width, height);
        self.tableView.tableFooterView = footer;
    }
}
- (void)updateStatus:(NSString *)text {
    self.updateStatusLabel.text = text;
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:2] withRowAnimation:UITableViewRowAnimationNone];
}
- (void)checkForUpdates {
    if (self.updateInProgress) return;
    self.updateInProgress = YES;
    [self updateStatus:@"正在检查官方线路，超时将自动尝试加速线路…"];
    __weak typeof(self) weakSelf = self;
    [LCOSUpdateManager.shared checkForUpdatesWithCompletion:^(NSDictionary *release, NSError *error) {
        LCOSSettingsView *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.updateInProgress = NO;
        if (error) { [strongSelf updateStatus:error.localizedDescription]; return; }
        if (!release) {
            [strongSelf updateStatus:[NSString stringWithFormat:@"当前版本：%@，已是最新版本。", LCOSUpdateManager.shared.currentVersion]];
            NSString *ignored = [NSUserDefaults.standardUserDefaults stringForKey:@"LCOSIgnoredReleaseVersion"];
            if (ignored.length) {
                [strongSelf presentAlert:@"已忽略更新" message:[NSString stringWithFormat:@"版本 %@ 已被忽略。\n点击“恢复检查”后，下次会重新提示该版本。", ignored] actionTitle:@"恢复检查" handler:^{
                    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"LCOSIgnoredReleaseVersion"];
                }];
            }
            return;
        }
        [strongSelf updateStatus:[NSString stringWithFormat:@"发现新版本：%@", release[@"version"]]];
        NSString *message = [NSString stringWithFormat:@"当前：%@\n新版：%@\n\n%@", LCOSUpdateManager.shared.currentVersion, release[@"version"], release[@"body"]];
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"发现新版本" message:message preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"立即下载" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { [strongSelf downloadRelease:release]; }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"忽略此版本" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
            [LCOSUpdateManager.shared ignoreRelease:release];
            [strongSelf updateStatus:[NSString stringWithFormat:@"已忽略版本 %@", release[@"version"]]];
        }]];
        [strongSelf presentViewController:alert animated:YES completion:nil];
    }];
}
- (void)downloadRelease:(NSDictionary *)release {
    self.updateInProgress = YES;
    [self updateStatus:@"正在下载、校验并覆盖模块…"];
    __weak typeof(self) weakSelf = self;
    [LCOSUpdateManager.shared downloadAndInstallRelease:release completion:^(NSError *error) {
        LCOSSettingsView *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.updateInProgress = NO;
        if (error) {
            [strongSelf updateStatus:error.localizedDescription];
            [strongSelf presentAlert:@"更新未完成" message:error.localizedDescription];
            return;
        }
        [strongSelf updateStatus:@"下载成功，请签名后重启 LiveContainer。"];
        [strongSelf presentViewController:[[LCOSSigningView alloc] init] animated:YES completion:nil];
    }];
}
- (void)presentAlert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"完成" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)presentAlert:(NSString *)title message:(NSString *)message actionTitle:(NSString *)actionTitle handler:(dispatch_block_t)handler {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:actionTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { if (handler) handler(); }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"完成" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end

#import <AVFoundation/AVFoundation.h>

/// Agregado de TK Music: qué lado de una canción estéreo suena, copiado a
/// los dos parlantes (0 = los dos, 1 = izquierdo, 2 = derecho).
@interface TKChannelSide : NSObject

/// Se puede cambiar mientras suena.
@property(nonatomic) int side;

/// Engancha el proceso a [item], que ya tiene que estar listo para sonar.
/// Mientras nunca se elija un lado no toca nada.
- (void)attachToItem:(AVPlayerItem *)item;

@end

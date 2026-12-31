// The first plan in each list is the structural default. The calibrator
// may only compare plans that the application can run on this layout.
export const ordinaryPlans=Object.freeze(['regular','rescue','late','pressure','pressureFast']);
export const twinPlans=Object.freeze(['twin','opening','regular']);
export const branchPlans=Object.freeze(['branches',...ordinaryPlans]);

// Offline overrides for complete ordinary templates, indexed by geometry.
export const profiles=new Map([
    // Two fresh batches, opening 92+85 vs full 81+81. Mean cost 52%.
    ['231-1415822013-3425818550','opening'],
]);
